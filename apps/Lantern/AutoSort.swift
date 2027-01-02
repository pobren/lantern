// Auto sort (Paul, 29 Dec 2026, for 1.10): new mail sorted into folders you describe in your own words, using
// Apple Intelligence on this device, so no email leaves it and it costs nothing to run.
//
// Fastmail (and most JMAP servers) offer no way for an app to add server rules, so the app moves each email
// itself: on the Mac as mail arrives (the app keeps running in the menu bar), on iPhone and iPad when the app opens
// or iOS gives it background time. Mail that arrives with no device awake waits in the Inbox until one is.
//
// How one email is sorted: a sender you corrected before goes where you said; anything else goes to Apple's
// on-device model with your folder descriptions, the sender, subject, the first part of the email, whether it came
// through a mailing list and whether you've ever written to the sender (AutoSortModel.swift). The model can only
// answer with one of your folders or the Inbox. Each sorted email shows why, with Back to Inbox and Wrong folder;
// corrections become examples for the model, and "Always" keeps that sender in that folder.
//
// Everything is kept on this device: the folder descriptions, which emails were checked and the last moves.

import SwiftUI

struct SortRule: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var folderId: String
    var brief: String
}

/// One email Auto sort moved, for the reason line, Undo and Wrong folder.
struct SortedMove: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    let emailId: String
    let account: String
    var folderId: String
    var folderName: String
    var reason: String
    let sender: String
    let senderName: String
    let subject: String
    let date: Date
    var undone = false
    /// Moved again by you with Wrong folder.
    var corrected = false
    /// You asked for this sender's mail to go there every time.
    var always = false
}

@MainActor
final class AutoSort: ObservableObject {
    static let shared = AutoSort()

    /// The feature's name, in one place (a working name until Paul confirms it). Every phrase uses this.
    static var name: String { String(localized: "Auto sort") }

    /// Saved for a sender you said should stay in the Inbox.
    static let inboxMark = "inbox"

    struct Example: Codable, Hashable {
        let sender: String
        let subject: String
        let folderId: String
    }

    struct Saved: Codable {
        var on: [String: Bool] = [:]
        var rules: [String: [SortRule]] = [:]
        /// Account, then sender address, then folder id (or inboxMark).
        var senders: [String: [String: String]] = [:]
        /// Emails already looked at, so each is asked about once.
        var checked: [String: [String]] = [:]
        /// When it was turned on: only mail from then on is sorted as it arrives.
        var since: [String: Date] = [:]
        var history: [SortedMove] = []
        var examples: [String: [Example]] = [:]
    }

    private static let key = "autoSort"

    @Published private(set) var saved: Saved = {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }()

    /// Accounts being sorted right now, so a push that lands mid sort doesn't start a second one.
    var running = Set<String>()

    private func change(_ edit: (inout Saved) -> Void) {
        edit(&saved)
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    // MARK: Settings

    func isOn(_ account: String) -> Bool {
        saved.on[account] == true && PrivateAI.available && rules(account).contains { !$0.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func switchedOn(_ account: String) -> Bool { saved.on[account] == true }

    func set(_ account: String, on: Bool) {
        change {
            $0.on[account] = on
            // Mail already in the Inbox stays put: from now on only new mail is sorted (or use Sort the Inbox now).
            if on { $0.since[account] = Date() }
        }
    }

    func rules(_ account: String) -> [SortRule] { saved.rules[account] ?? [] }

    func setRules(_ rules: [SortRule], account: String) {
        change {
            $0.rules[account] = rules
            // New descriptions: let Sort the Inbox now look at everything again.
            $0.checked[account] = nil
        }
    }

    // MARK: Senders and examples

    func senderFolder(_ address: String, account: String) -> String? { saved.senders[account]?[address.lowercased()] }

    func remember(_ address: String, folder: String, account: String) {
        guard !address.isEmpty else { return }
        change { $0.senders[account, default: [:]][address.lowercased()] = folder }
    }

    func forget(_ address: String, account: String) {
        change { $0.senders[account]?[address.lowercased()] = nil }
    }

    func examples(_ account: String) -> [Example] { saved.examples[account] ?? [] }

    func learn(_ m: SortedMove, folder: String) {
        change {
            var list = $0.examples[m.account] ?? []
            list.removeAll { $0.sender == m.sender && $0.subject == m.subject }
            list.insert(Example(sender: m.sender, subject: m.subject, folderId: folder), at: 0)
            $0.examples[m.account] = Array(list.prefix(6))
        }
    }

    // MARK: What happened

    func checked(_ account: String) -> Set<String> { Set(saved.checked[account] ?? []) }

    func since(_ account: String) -> Date { saved.since[account] ?? Date() }

    func done(_ ids: [String], moves: [SortedMove], account: String) {
        guard !ids.isEmpty || !moves.isEmpty else { return }
        change {
            $0.checked[account] = Array(((($0.checked[account] ?? []) + ids).suffix(1000)))
            $0.history = Array((moves.reversed() + $0.history).prefix(300))
        }
    }

    /// The latest move of this email, while it's still where Auto sort (or your correction) put it.
    func move(for item: Item) -> SortedMove? {
        saved.history.first { $0.account == item.account.id && $0.emailId == item.email.id && !$0.undone }
    }

    func update(_ m: SortedMove, _ edit: (inout SortedMove) -> Void) {
        change {
            guard let i = $0.history.firstIndex(where: { $0.id == m.id }) else { return }
            edit(&$0.history[i])
        }
    }

    /// The name shown for a folder, with the folders it sits in ("Shopping / Receipts").
    static func title(_ box: Mailbox, in s: AccountState) -> String {
        let parents = s.tree.first { $0.box.id == box.id }?.ancestors.compactMap { s.box(id: $0)?.name } ?? []
        return (parents + [box.name]).joined(separator: " / ")
    }

    /// Folders it can sort into: not the Inbox, and not your own mail or mail on its way out.
    static func folders(_ s: AccountState) -> [FolderEntry] {
        AlertFolders.offered(s.tree).filter { $0.box.role != "inbox" }
    }
}

// MARK: Sorting

extension Store {
    /// Sorts new Inbox mail for one account. Runs after each Inbox check (on a push, on opening the app, in the
    /// background). With `inboxNow`, looks at the newest 50 Inbox emails it hasn't checked, whatever their date.
    @discardableResult
    func autoSort(_ s: AccountState, inboxNow: Bool = false) async -> Int {
        let auto = AutoSort.shared
        guard auto.isOn(s.id), !isSample(s), !auto.running.contains(s.id), let inbox = s.box("inbox") else { return 0 }
        auto.running.insert(s.id)
        defer { auto.running.remove(s.id) }

        let rules = auto.rules(s.id).filter { !$0.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        var byName: [String: Mailbox] = [:]
        var choices: [SortChoice] = []
        for r in rules {
            guard let box = s.box(id: r.folderId), box.id != inbox.id else { continue }
            let name = AutoSort.title(box, in: s)
            guard byName[name] == nil else { continue }
            byName[name] = box
            choices.append(SortChoice(name: name, brief: r.brief.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        guard !choices.isEmpty else { return 0 }

        let checked = auto.checked(s.id)
        let since = auto.since(s.id)
        let mine = Set(s.identities.map { $0.email.lowercased() })
        let waiting = s.inbox
            .filter { !checked.contains($0.id) && !$0.isDraft && !$0.isFlagged && !mine.contains($0.sender.email.lowercased()) }
            .filter { inboxNow || $0.date >= since }
            .sorted { $0.date < $1.date }
            .prefix(inboxNow ? 50 : 20)
        guard !waiting.isEmpty else { return 0 }

        let facts = await sortFacts(Array(waiting), in: s)
        let examples = auto.examples(s.id).compactMap { x -> SortExample? in
            let folder = x.folderId == AutoSort.inboxMark ? SortBrain.inbox : s.box(id: x.folderId).map { AutoSort.title($0, in: s) }
            return folder.map { SortExample(sender: x.sender, subject: x.subject, folder: $0) }
        }

        var patches: [String: [String: Any]] = [:]
        var moves: [SortedMove] = []
        var done: [String] = []
        for e in waiting {
            let address = e.sender.email.lowercased()
            var target: Mailbox?
            var reason = ""
            if let chosen = auto.senderFolder(address, account: s.id) {
                if chosen != AutoSort.inboxMark, let box = s.box(id: chosen) {
                    target = box
                    reason = String(localized: "You asked for mail from \(e.sender.display) to go here.")
                }
            } else {
                let f = facts[e.id] ?? SortFacts(fromName: e.sender.name ?? "", fromAddress: e.sender.email, subject: e.title,
                                                 text: e.preview ?? "", mailingList: false, wroteBefore: false)
                switch await SortBrain.choose(f, folders: choices, examples: examples) {
                case .later: continue   // asked again next time
                case .leave: break
                case .folder(let name, let why):
                    target = byName[name]
                    reason = why
                }
            }
            done.append(e.id)
            // Moved or opened somewhere else while the model was thinking: leave it be.
            guard let box = target, box.id != inbox.id, s.inbox.contains(where: { $0.id == e.id }) else { continue }
            patches[e.id] = ["mailboxIds/\(inbox.id)": NSNull(), "mailboxIds/\(box.id)": true]
            moves.append(SortedMove(emailId: e.id, account: s.id, folderId: box.id, folderName: AutoSort.title(box, in: s),
                                    reason: reason, sender: address, senderName: e.sender.display, subject: e.title, date: Date()))
        }

        auto.done(done, moves: moves, account: s.id)
        guard !patches.isEmpty else { return 0 }
        let ids = Set(patches.keys)
        s.inbox.removeAll { ids.contains($0.id) }
        list.removeAll { $0.account.id == s.id && ids.contains($0.email.id) }
        await apply(patches, in: s)
        return moves.count
    }

    /// What the model needs that the Inbox list doesn't have, in one request: the start of each email's text, its
    /// mailing list headers, and whether you've written to each sender (one Sent search per sender).
    private func sortFacts(_ emails: [Email], in s: AccountState) async -> [String: SortFacts] {
        guard let acc = s.client.accountId else { return [:] }
        let listId = "header:List-Id:asText", unsub = "header:List-Unsubscribe:asText"
        var calls: [[Any]] = [["Email/get", ["accountId": acc, "ids": emails.map(\.id),
                                             "properties": ["id", "textBody", "bodyValues", listId, unsub],
                                             "fetchTextBodyValues": true, "maxBodyValueBytes": 3000], "g"]]
        let senders = Array(Set(emails.map { $0.sender.email.lowercased() }.filter { $0.contains("@") }))
        if let sent = s.box("sent") {
            for (i, a) in senders.enumerated() {
                calls.append(["Email/query", ["accountId": acc, "filter": ["operator": "AND", "conditions": [["inMailbox": sent.id], ["to": a]]],
                                              "limit": 1], "w\(i)"])
            }
        }
        let r = (try? await s.client.call(calls)) ?? [:]
        var wrote = Set<String>()
        for (i, a) in senders.enumerated() where !((r["w\(i)"]?["ids"] as? [String]) ?? []).isEmpty { wrote.insert(a) }

        var texts: [String: (text: String, list: Bool)] = [:]
        for item in (r["g"]?["list"] as? [[String: Any]]) ?? [] {
            guard let id = item["id"] as? String else { continue }
            let parts = (item["textBody"] as? [[String: Any]]) ?? []
            let values = (item["bodyValues"] as? [String: [String: Any]]) ?? [:]
            let text = parts.compactMap { $0["partId"] as? String }.compactMap { values[$0]?["value"] as? String }
                .joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
            let list = !((item[listId] as? String) ?? "").isEmpty || !((item[unsub] as? String) ?? "").isEmpty
            texts[id] = (text, list)
        }

        var out: [String: SortFacts] = [:]
        for e in emails {
            let t = texts[e.id]
            let body = PrivateAI.withoutQuotes(t?.text ?? "")
            out[e.id] = SortFacts(fromName: e.sender.name ?? "", fromAddress: e.sender.email, subject: e.title,
                                  text: body.isEmpty ? (e.preview ?? "") : body,
                                  mailingList: t?.list ?? false, wroteBefore: wrote.contains(e.sender.email.lowercased()))
        }
        return out
    }

    /// Back to Inbox: puts the email back and remembers that it belonged there, as an example for next time.
    func undoSort(_ m: SortedMove) async {
        guard let s = accounts.first(where: { $0.id == m.account }), let inbox = s.box("inbox") else { return }
        await apply([m.emailId: ["mailboxIds/\(m.folderId)": NSNull(), "mailboxIds/\(inbox.id)": true]], in: s)
        AutoSort.shared.update(m) { $0.undone = true }
        AutoSort.shared.learn(m, folder: AutoSort.inboxMark)
        await refresh()
    }

    /// Wrong folder: moves it where it belongs, and keeps that as an example for the model.
    func resort(_ m: SortedMove, to box: Mailbox) async {
        guard let s = accounts.first(where: { $0.id == m.account }), box.id != m.folderId else { return }
        await apply([m.emailId: ["mailboxIds/\(m.folderId)": NSNull(), "mailboxIds/\(box.id)": true]], in: s)
        let title = AutoSort.title(box, in: s)
        AutoSort.shared.update(m) { $0.folderId = box.id; $0.folderName = title; $0.corrected = true }
        AutoSort.shared.learn(m, folder: box.role == "inbox" ? AutoSort.inboxMark : box.id)
        list.removeAll { $0.account.id == s.id && $0.email.id == m.emailId }
        await refresh()
    }

    /// Always: this sender's mail goes straight to this folder from now on, without asking the model.
    func sortAlways(_ m: SortedMove) {
        guard let s = accounts.first(where: { $0.id == m.account }) else { return }
        let folder = s.box(id: m.folderId)?.role == "inbox" ? AutoSort.inboxMark : m.folderId
        AutoSort.shared.remember(m.sender, folder: folder, account: m.account)
        AutoSort.shared.update(m) { $0.always = true }
    }

}

// MARK: Settings

/// The row in Settings > Reading that opens Auto sort.
struct AutoSortSection: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var auto = AutoSort.shared
    @State private var open = false

    var body: some View {
        Section {
            Button { open = true } label: {
                HStack {
                    Label(AutoSort.name, systemImage: "tray.and.arrow.down.fill")
                    Spacer()
                    if store.accounts.contains(where: { auto.isOn($0.id) }) {
                        Text("On").foregroundStyle(.secondary)
                    } else {
                        Text("Off").foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!PrivateAI.available)
            .accessibilityIdentifier("auto-sort")
        } footer: {
            Text(PrivateAI.available
                 ? String(localized: "Sorts new mail into folders you describe in your own words, using Apple Intelligence on this device. Your email never leaves it.")
                 : PrivateAI.unavailableReason)
        }
        .sheet(isPresented: $open) { AutoSortView().environmentObject(store) }
    }
}

private struct SenderRow: Identifiable {
    let state: AccountState
    let sender: String
    let folder: String
    let id: String
}

struct AutoSortView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auto = AutoSort.shared

    var body: some View {
        NavigationStack {
            Form {
                ForEach(store.accounts.filter { !store.isSample($0) }) { s in
                    AutoSortAccount(state: s, several: store.accounts.count > 1)
                }
                remembered
                recent
            }
            .formStyle(.grouped)
            .navigationTitle(AutoSort.name)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 560)
        #endif
    }

    @ViewBuilder private var remembered: some View {
        let rows = store.accounts.flatMap { s in
            (auto.saved.senders[s.id] ?? [:]).sorted { $0.key < $1.key }.map { SenderRow(state: s, sender: $0.key, folder: $0.value, id: s.id + "/" + $0.key) }
        }
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.sender).lineLimit(1)
                            Text(row.folder == AutoSort.inboxMark ? String(localized: "Stays in the Inbox")
                                 : row.state.box(id: row.folder).map { AutoSort.title($0, in: row.state) } ?? String(localized: "A folder that's gone"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { auto.forget(row.sender, account: row.state.id) } label: { Label("Forget", systemImage: "xmark.circle") }
                            .buttonStyle(.borderless)
                    }
                }
            } header: { Text("Senders you chose a folder for") } footer: {
                Text("Mail from these senders goes straight to that folder, without asking Apple Intelligence.")
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let moves = Array(auto.saved.history.prefix(25))
        if !moves.isEmpty {
            Section("Recently sorted") {
                ForEach(moves) { m in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.subject).lineLimit(1)
                            Text("\(m.senderName), moved to \(m.folderName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if !m.reason.isEmpty { Text(m.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                        Spacer()
                        if m.undone {
                            Text("Back in the Inbox").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button { Task { await store.undoSort(m) } } label: { Label("Back to Inbox", systemImage: "arrow.uturn.backward") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }
        }
    }
}

/// One account's switch and folders.
struct AutoSortAccount: View {
    @EnvironmentObject var store: Store
    @ObservedObject var state: AccountState
    @ObservedObject private var auto = AutoSort.shared
    let several: Bool
    @State private var working = false
    @State private var result: String?

    var body: some View {
        let folders = AutoSort.folders(state)
        let rules = auto.rules(state.id)
        Section {
            Toggle(isOn: Binding(get: { auto.switchedOn(state.id) }, set: { auto.set(state.id, on: $0) })) {
                Text("Sort new mail")
            }
            ForEach(rules) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Picker(selection: binding(r).folderId) {
                            ForEach(folders) { f in
                                Text(String(repeating: "   ", count: f.depth) + f.box.name).tag(f.box.id)
                            }
                        } label: {
                            Label("Folder", systemImage: "folder")
                        }
                        Button(role: .destructive) { auto.setRules(rules.filter { $0.id != r.id }, account: state.id) } label: {
                            Label("Remove", systemImage: "trash")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    // No label: on the Mac a Form puts a TextField's title on the left and squeezes the box to
                    // nothing (Paul, 2 Jan 2027: nowhere to type). The words show as the prompt inside the box.
                    TextField("", text: binding(r).brief, prompt: Text("What belongs here, in your own words"), axis: .vertical)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(2...4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 2)
            }
            Button {
                let used = Set(rules.map(\.folderId))
                guard let next = folders.first(where: { !used.contains($0.box.id) && $0.box.role == nil }) ?? folders.first else { return }
                auto.setRules(rules + [SortRule(folderId: next.box.id, brief: "")], account: state.id)
            } label: { Label("Add a folder", systemImage: "plus.circle") }
            .disabled(folders.isEmpty)
            Button {
                Task {
                    working = true
                    result = nil
                    let n = await store.autoSort(state, inboxNow: true)
                    working = false
                    result = n == 0 ? String(localized: "Nothing needed moving.") : String(localized: "Moved \(n) emails.")
                }
            } label: {
                HStack {
                    Label("Sort the Inbox now", systemImage: "wand.and.stars")
                    if working { ProgressView().controlSize(.small) }
                }
            }
            .disabled(working || !auto.isOn(state.id))
            if let result { Text(result).font(.caption).foregroundStyle(.secondary) }
        } header: {
            Text(several ? state.account.label : String(localized: "Your folders"))
        } footer: {
            Text("Say what belongs in each folder as you'd tell a friend, such as \"bills, receipts and payment confirmations\". Anything that fits none stays in the Inbox. Your mail server can't run these itself, so JMAP Connect moves the mail: as it arrives while the app is open on a Mac, or when you open it on iPhone and iPad.")
        }
    }

    private func binding(_ r: SortRule) -> Binding<SortRule> {
        Binding(get: { auto.rules(state.id).first { $0.id == r.id } ?? r }, set: { new in
            auto.setRules(auto.rules(state.id).map { $0.id == r.id ? new : $0 }, account: state.id)
        })
    }
}

// MARK: Reading

/// Above an email Auto sort moved: why, Back to Inbox, Wrong folder, and Always for this sender.
struct AutoSortBar: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var auto = AutoSort.shared
    let item: Item

    var body: some View {
        if let m = auto.move(for: item), item.email.mailboxIds[m.folderId] == true || m.corrected,
           let s = store.state(for: item.account) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "tray.and.arrow.down").foregroundStyle(Look.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.corrected ? String(localized: "You moved this to \(m.folderName)")
                         : String(localized: "\(AutoSort.name) put this in \(m.folderName)"))
                        .font(.callout)
                    if !m.reason.isEmpty && !m.corrected {
                        Text(m.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if m.corrected {
                    if m.always {
                        Label("Always", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button { store.sortAlways(m) } label: {
                            Label("Always for \(m.senderName)", systemImage: "person.crop.circle.badge.checkmark")
                        }
                        .help("Mail from this sender goes straight here from now on")
                    }
                } else {
                    Button { Task { await store.undoSort(m) } } label: { Label("Back to Inbox", systemImage: "arrow.uturn.backward") }
                    Menu {
                        ForEach(AutoSort.folders(s).filter { $0.box.id != m.folderId }) { f in
                            Button(String(repeating: "   ", count: f.depth) + f.box.name) { Task { await store.resort(m, to: f.box) } }
                        }
                    } label: {
                        Label("Wrong folder", systemImage: "folder.badge.questionmark")
                    }
                    .fixedSize()
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Look.accent.opacity(0.08)))
            .padding(.horizontal, 22).padding(.bottom, 8)
        }
    }
}
