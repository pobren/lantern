// Templates and snippets (Paul, 10 Dec 2026).
//
// Templates are whole emails you send again and again. They live as emails in a Templates folder on your own mail
// server, so every device (and any other mail app) sees the same ones, with nothing kept by us.
// A template whose subject starts with ; is a snippet: type its name, such as ;addr, then a space, anywhere in an
// email and it's swapped for the text. Snippets also sit in the Templates menu.

import Foundation
import SwiftUI

struct MailTemplate: Identifiable, Hashable {
    let id: String
    let account: String
    let subject: String
    let text: String

    var isSnippet: Bool { subject.hasPrefix(";") }
    /// A snippet's name, as typed after the ; (lower case).
    var key: String { String(subject.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased() }
    var name: String { isSnippet ? subject : (subject.isEmpty ? String(localized: "(No subject)") : subject) }
}

@MainActor
final class Templates: ObservableObject {
    static let shared = Templates()
    /// By account id.
    @Published private(set) var all: [String: [MailTemplate]] = [:]
    private var loaded: [String: Date] = [:]

    static func folder(_ s: AccountState) -> Mailbox? {
        s.box("templates") ?? s.mailboxes.first { $0.parentId == nil && $0.name == "Templates" }
    }

    func templates(_ account: String?) -> [MailTemplate] { account.flatMap { all[$0] } ?? [] }

    /// A snippet by name, from the account being written from first, then any other.
    func snippet(_ key: String, account: String?) -> MailTemplate? {
        let k = key.lowercased()
        if let t = templates(account).first(where: { $0.isSnippet && $0.key == k }) { return t }
        return all.values.joined().first { $0.isSnippet && $0.key == k }
    }

    /// Fetches the Templates folder (at most once a minute, unless `force`).
    func load(_ s: AccountState, force: Bool = false) async {
        if !force, let last = loaded[s.id], Date().timeIntervalSince(last) < 60 { return }
        loaded[s.id] = Date()
        guard let box = Self.folder(s), let acc = s.client.accountId else { all[s.id] = []; return }
        do {
            let r = try await s.client.call([
                ["Email/query", ["accountId": acc, "filter": ["inMailbox": box.id],
                                 "sort": [["property": "subject", "isAscending": true]], "limit": 200], "q"],
                ["Email/get", ["accountId": acc, "#ids": ["resultOf": "q", "name": "Email/query", "path": "/ids"],
                               "properties": ["subject", "textBody", "bodyValues"],
                               "fetchTextBodyValues": true, "maxBodyValueBytes": 64_000], "g"]
            ])
            var out: [MailTemplate] = []
            for e in (r["g"]?["list"] as? [[String: Any]]) ?? [] {
                guard let id = e["id"] as? String else { continue }
                let parts = (e["textBody"] as? [[String: Any]]) ?? []
                let values = (e["bodyValues"] as? [String: [String: Any]]) ?? [:]
                let text = parts.compactMap { $0["partId"] as? String }.compactMap { values[$0]?["value"] as? String }
                    .joined(separator: "\n\n").replacingOccurrences(of: "\r\n", with: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(MailTemplate(id: id, account: s.id, subject: e["subject"] as? String ?? "", text: text))
            }
            all[s.id] = out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch {
            loaded[s.id] = nil
        }
    }

    /// Saves a template (or a snippet, if the name starts with ;) in the account's Templates folder, making the
    /// folder the first time.
    func save(subject: String, text: String, in s: AccountState) async throws {
        guard let acc = s.client.accountId else { throw JMAPError.missing("an account") }
        var box = Self.folder(s)
        if box == nil {
            try await s.client.createMailbox(name: "Templates", parentId: nil)
            s.mailboxes = try await s.client.mailboxes()
            box = Self.folder(s)
        }
        guard let box else { throw JMAPError.missing("a Templates folder") }
        let me = s.identities.first
        var email: [String: Any] = [
            "mailboxIds": [box.id: true],
            "keywords": ["$seen": true],
            "subject": subject,
            "bodyValues": ["body": ["value": text]],
            "textBody": [["partId": "body", "type": "text/plain"]]
        ]
        if let me { email["from"] = [["name": me.name, "email": me.email]] }
        let r = try await s.client.call([["Email/set", ["accountId": acc, "create": ["t": email]], "c"]])
        if let failed = r["c"]?["notCreated"] as? [String: Any], let first = failed.values.first as? [String: Any] {
            throw JMAPError.method(first["type"] as? String ?? "notCreated", first["description"] as? String)
        }
        await load(s, force: true)
    }

    func delete(_ t: MailTemplate, in s: AccountState) async {
        try? await s.client.destroy([t.id])
        await load(s, force: true)
    }

    /// Text just typed that ends in a snippet's name and a space or new line: the range of ";name" and its snippet.
    func expansion(in text: String, at cursor: String.Index, account: String?) -> (Range<String.Index>, MailTemplate)? {
        guard cursor > text.startIndex else { return nil }
        let before = text[..<cursor]
        guard let last = before.last, last == " " || last == "\n" else { return nil }
        let word = before.dropLast()
        guard let semi = word.lastIndex(of: ";") else { return nil }
        let key = word[word.index(after: semi)...]
        guard !key.isEmpty, key.count <= 30, !key.contains(where: { $0 == " " || $0 == "\n" }) else { return nil }
        // Only at the start of a word, so a ; inside a sentence (like this;) stays as it is.
        if semi > text.startIndex, let prev = text[..<semi].last, !(prev == " " || prev == "\n") { return nil }
        guard let t = snippet(String(key), account: account) else { return nil }
        return (semi..<before.index(before: cursor), t)
    }
}

/// The Templates button in compose: pick a template or snippet, or save what you've written as one.
struct TemplatesMenu: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var templates = Templates.shared
    let account: Account?
    let use: (MailTemplate) -> Void
    let saveCurrent: () -> Void

    var body: some View {
        let list = templates.templates(account?.id)
        Menu {
            let whole = list.filter { !$0.isSnippet }
            let snippets = list.filter(\.isSnippet)
            if list.isEmpty {
                Text("No templates yet")
            }
            if !whole.isEmpty {
                Section("Templates") {
                    ForEach(whole) { t in Button { use(t) } label: { Label(t.name, systemImage: "doc.text") } }
                }
            }
            if !snippets.isEmpty {
                Section("Snippets (type the name and a space)") {
                    ForEach(snippets) { t in Button { use(t) } label: { Label(t.name, systemImage: "text.insert") } }
                }
            }
            Divider()
            Button(action: saveCurrent) { Label("Save as template…", systemImage: "square.and.arrow.down") }
        } label: {
            Label("Templates", systemImage: "doc.text")
        }
        .help("Templates and snippets")
        #if os(macOS)
        .menuStyle(.borderlessButton).fixedSize()
        #endif
        .task(id: account?.id) {
            if let account, let s = store.state(for: account) { await templates.load(s) }
        }
    }
}

/// Names and saves the email being written as a template.
struct SaveTemplateSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let account: Account?
    let text: String
    @State var name: String
    @State private var saving = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as template").font(.headline)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
            Text("Start the name with ; to make a snippet, such as ;thanks. Type that and a space in any email to drop the text in.")
                .font(.footnote).foregroundStyle(.secondary)
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            HStack {
                Button(role: .cancel) { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                Spacer()
                Button {
                    guard let account, let s = store.state(for: account) else { return }
                    saving = true
                    Task {
                        do { try await Templates.shared.save(subject: name.trimmingCharacters(in: .whitespaces), text: text, in: s); dismiss() }
                        catch { problem = error.localizedDescription }
                        saving = false
                    }
                } label: { Label("Save", systemImage: "checkmark") }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(saving || name.trimmingCharacters(in: .whitespaces).isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 360)
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
    }
}
