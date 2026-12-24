// Fastmail Masked Email: make a new private address for a website or a person, copy it, and turn old ones off.
// Uses Fastmail's own JMAP extension (https://www.fastmail.com/dev/). The API token needs Masked Email access.
//
// Sign in with Fastmail can't include Masked Email yet: its scope is only for apps Fastmail has registered, and asking
// for it gave "this request is invalid" (Paul's test 20 Nov 2026). So the Masked Email screen offers Turn on, which
// asks once for an API token with only Masked Email ticked and keeps it beside the sign in (Paul, 6 Dec 2026, for 1.3).
// The same works for an API token account whose token was made without Masked Email.

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct MaskedAddress: Codable, Identifiable, Hashable {
    let id: String
    let email: String
    var state: String            // pending, enabled, disabled or deleted
    var forDomain: String?
    var description: String?
    var lastMessageAt: String?
    var createdAt: String?

    var title: String {
        if let d = description, !d.isEmpty { return d }
        if let f = forDomain, !f.isEmpty { return f.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "") }
        return email
    }
}

extension JMAPClient {
    static let masked = "https://www.fastmail.com/dev/maskedemail"

    /// Whether the server offers Masked Email: Fastmail always, and any other server that advertises the same
    /// capability (Stalwart has a MaskedEmail object too), such as Kagi Mail if it turns it on (Mike, 21 Dec 2026).
    var canMasked: Bool { capabilities[Self.masked] != nil }

    private var maskedAccount: String? { session?.primaryAccounts[Self.masked] ?? accountId }

    func maskedAddresses() async throws -> [MaskedAddress] {
        if session == nil { try await connect() }
        guard let acc = maskedAccount else { throw JMAPError.missing("Masked Email") }
        let r = try await call([["MaskedEmail/get", ["accountId": acc, "ids": NSNull()], "m"]], using: [Self.core, Self.masked])
        return try Self.decode([MaskedAddress].self, from: r["m"]?["list"]).filter { $0.state != "deleted" }
    }

    func newMaskedAddress(description: String, website: String) async throws -> MaskedAddress {
        if session == nil { try await connect() }
        guard let acc = maskedAccount else { throw JMAPError.missing("Masked Email") }
        var create: [String: Any] = ["state": "enabled", "description": description]
        let site = website.trimmingCharacters(in: .whitespacesAndNewlines)
        if !site.isEmpty { create["forDomain"] = site.contains("://") ? site : "https://" + site }
        let r = try await call([["MaskedEmail/set", ["accountId": acc, "create": ["n": create]], "s"]], using: [Self.core, Self.masked])
        guard let made = (r["s"]?["created"] as? [String: Any])?["n"] as? [String: Any],
              let id = made["id"] as? String, let email = made["email"] as? String else {
            let why = ((r["s"]?["notCreated"] as? [String: Any])?["n"] as? [String: Any])?["description"] as? String
            throw JMAPError.method("notCreated", why ?? "Fastmail didn't make the address")
        }
        return MaskedAddress(id: id, email: email, state: "enabled", forDomain: create["forDomain"] as? String,
                             description: description, lastMessageAt: nil, createdAt: nil)
    }

    func setMaskedState(_ id: String, _ state: String) async throws {
        if session == nil { try await connect() }
        guard let acc = maskedAccount else { throw JMAPError.missing("Masked Email") }
        _ = try await call([["MaskedEmail/set", ["accountId": acc, "update": [id: ["state": state]]], "s"]], using: [Self.core, Self.masked])
    }
}

/// A separate API token just for Masked Email, kept beside an account whose own sign in can't make masked addresses.
/// Kept in this device's Keychain at "<account id>.masked", and in iCloud Keychain so the person's other devices
/// find it without pasting it again (the same as other saved API tokens, Paul 19 Nov).
@MainActor
enum MaskedKey {
    nonisolated static func keychainId(_ accountId: String) -> String { accountId + ".masked" }

    private static func saved(_ s: AccountState) -> SavedKeys.Saved {
        SavedKeys.Saved(kind: "fastmail-masked", sessionURL: FastmailOAuth.sessionURL, username: s.account.username)
    }

    /// The account's Masked Email token: this device's, or one saved from another device.
    static func token(_ s: AccountState) -> String? {
        if let own = Keychain.read(keychainId(s.id)) { return own }
        guard let synced = SavedKeys.token(saved(s)) else { return nil }
        Keychain.save(keychainId(s.id), synced)
        return synced
    }

    nonisolated static func client(_ token: String) -> JMAPClient {
        JMAPClient(sessionURL: URL(string: FastmailOAuth.sessionURL)!, token: token, needsMail: false)
    }

    /// Checks a pasted token can make masked addresses for this account, then keeps it. Returns the addresses.
    static func turnOn(_ s: AccountState, token raw: String) async throws -> [MaskedAddress] {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw Problem.empty }
        let c = client(token)
        let session: JMAPSession
        do { session = try await c.connect() } catch JMAPError.signIn { throw Problem.refused }
        guard session.primaryAccounts[JMAPClient.masked] != nil else { throw Problem.noMasked }
        // A token from a different Fastmail login would make addresses there, not here.
        let mine = s.client.session?.username ?? s.account.username
        if !mine.isEmpty, session.username.lowercased() != mine.lowercased() { throw Problem.otherAccount(session.username) }
        let list = try await c.maskedAddresses()
        Keychain.save(keychainId(s.id), token)
        if !s.account.username.isEmpty { SavedKeys.save(saved(s), token: token) }
        return list
    }

    /// Stops using the Masked Email token on this device and in iCloud Keychain (the token itself stays in Fastmail).
    static func turnOff(_ s: AccountState) {
        Keychain.delete(keychainId(s.id))
        SavedKeys.delete(saved(s))
    }

    /// When the account is removed. The iCloud copy stays, like the account's own saved key, so adding it back is one tap.
    nonisolated static func forget(accountId: String) { Keychain.delete(keychainId(accountId)) }

    enum Problem: LocalizedError {
        case empty, refused, noMasked, otherAccount(String)
        var errorDescription: String? {
            switch self {
            case .empty: return "Paste the token from Fastmail first."
            case .refused: return "Fastmail didn't accept that token. Copy it again from Fastmail and paste the whole token."
            case .noMasked: return "That token doesn't have Masked Email ticked. Make a new token in Fastmail with Masked Email ticked."
            case .otherAccount(let other): return String(localized: "That token is for \(other). Make one while signed in to this account in Fastmail.")
            }
        }
    }
}

/// The list of masked addresses for one account, with a button to make a new one.
struct MaskedEmailView: View {
    let state: AccountState
    @Environment(\.dismiss) private var dismiss
    @State private var list: [MaskedAddress] = []
    @State private var loading = true
    @State private var problem: String?
    @State private var making = false
    @State private var filter = ""
    @State private var copied: String?
    /// The client that makes masked addresses: the account's own, or one with its separate Masked Email token.
    @State private var client: JMAPClient?
    /// The account's sign in can't make masked addresses and there's no separate token yet: show Turn on.
    @State private var needsTurnOn = false
    @State private var usesOwnKey = false

    private var shown: [MaskedAddress] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let all = f.isEmpty ? list : list.filter { "\($0.title) \($0.email) \($0.forDomain ?? "")".lowercased().contains(f) }
        return all.sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }
    }

    var body: some View {
        NavigationStack {
            if needsTurnOn {
                MaskedTurnOnView(state: state) { got in
                    list = got
                    MaskedBook.shared.store(got, account: state.id)
                    usesOwnKey = true
                    client = MaskedKey.token(state).map(MaskedKey.client)
                    problem = nil
                    needsTurnOn = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                    }
                }
            } else {
                addresses
            }
        }
        .task { await load() }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }

    private var addresses: some View {
            List {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                if let copied {
                    Label("Copied \(copied)", systemImage: "doc.on.doc").foregroundStyle(.secondary)
                }
                Section {
                    ForEach(shown.filter { $0.state != "disabled" }) { row($0) }
                } header: { Text("On") }
                let off = shown.filter { $0.state == "disabled" }
                if !off.isEmpty {
                    Section {
                        ForEach(off) { row($0) }
                    } header: { Text("Off: mail to these goes to the bin") }
                }
            }
            .overlay { if loading { ProgressView() } }
            .searchable(text: $filter, prompt: "Search masked addresses")
            .sheetHeader("Masked Email", icon: "theatermasks.fill", tint: .indigo,
                         blurb: "A private address for each website, delivered to your inbox. Turn any of them off when the spam starts.")
            .navigationTitle("Masked Email")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { making = true } label: { Label("New masked address", systemImage: "plus") }
                        .disabled(client == nil)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
                if usesOwnKey {
                    ToolbarItem(placement: .secondaryAction) {
                        Button(role: .destructive) {
                            MaskedKey.turnOff(state)
                            usesOwnKey = false
                            client = nil
                            list = []
                            needsTurnOn = true
                        } label: { Label("Stop using the Masked Email token", systemImage: "key.slash") }
                    }
                }
            }
            .sheet(isPresented: $making) {
                if let client {
                    NewMaskedView(client: client) { made in
                        list.insert(made, at: 0)
                        MaskedBook.shared.changed(made, account: state.id)
                        copy(made.email)
                        UserDefaults.standard.set(true, forKey: GetStarted.maskedKey)
                    }
                }
            }
    }

    private func row(_ m: MaskedAddress) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.title).lineLimit(1)
                Text(m.email).font(.caption).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
            }
            Spacer()
            Button { copy(m.email) } label: { Label("Copy", systemImage: "doc.on.doc") }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .contextMenu { actions(m) }
        .swipeActions { actions(m) }
    }

    @ViewBuilder private func actions(_ m: MaskedAddress) -> some View {
        Button { copy(m.email) } label: { Label("Copy address", systemImage: "doc.on.doc") }
        if m.state == "disabled" {
            Button { Task { await change(m, "enabled") } } label: { Label("Turn on", systemImage: "checkmark.circle") }
        } else {
            Button { Task { await change(m, "disabled") } } label: { Label("Turn off", systemImage: "nosign") }
        }
        Button(role: .destructive) { Task { await change(m, "deleted") } } label: { Label("Delete", systemImage: "trash") }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        // A separate Masked Email token, from this device or another one, comes first.
        if let key = MaskedKey.token(state) {
            let c = MaskedKey.client(key)
            do {
                list = try await c.maskedAddresses()
                MaskedBook.shared.store(list, account: state.id)
                client = c
                usesOwnKey = true
                problem = nil
                return
            } catch JMAPError.signIn {
                // Deleted in Fastmail: forget it and ask for a new one.
                MaskedKey.turnOff(state)
            } catch {
                client = c
                usesOwnKey = true
                problem = error.localizedDescription
                return
            }
        }
        // Otherwise the account's own sign in, when it includes Masked Email.
        do {
            if state.client.session == nil { try await state.client.connect() }
            if state.client.usesFastmailOAuth && state.client.capabilities[JMAPClient.masked] == nil {
                needsTurnOn = true
                return
            }
            list = try await state.client.maskedAddresses()
            MaskedBook.shared.store(list, account: state.id)
            client = state.client
            problem = nil
        } catch {
            if Self.lacksMasked(error) { needsTurnOn = true } else { problem = error.localizedDescription }
        }
    }

    private func change(_ m: MaskedAddress, _ to: String) async {
        guard let client else { return }
        do {
            try await client.setMaskedState(m.id, to)
            if to == "deleted" { list.removeAll { $0.id == m.id } }
            else if let i = list.firstIndex(where: { $0.id == m.id }) { list[i].state = to }
            var now = m
            now.state = to
            MaskedBook.shared.changed(now, account: state.id)
        } catch { problem = Self.explain(error) }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = text
    }

    /// Whether an error means this sign in can't make masked addresses (rather than, say, no network).
    static func lacksMasked(_ error: Error) -> Bool {
        if case JMAPError.signIn = error { return true }
        let text = error.localizedDescription
        return text.localizedCaseInsensitiveContains("capability") || text.localizedCaseInsensitiveContains("forbidden")
            || text.localizedCaseInsensitiveContains("Masked Email")
    }

    static func explain(_ error: Error) -> String {
        lacksMasked(error)
            ? String(localized: "This sign in can't make masked addresses. Close Masked Email and open it again to turn it on.")
            : error.localizedDescription
    }
}

/// Turn on: asks once for a Fastmail API token with only Masked Email ticked, checks it, and keeps it.
struct MaskedTurnOnView: View {
    let state: AccountState
    let done: ([MaskedAddress]) -> Void
    @State private var token = ""
    @State private var working = false
    @State private var problem: String?

    /// Fastmail's API tokens page (Settings, Privacy & Security, Manage API tokens).
    static let tokensPage = URL(string: "https://app.fastmail.com/settings/security/tokens")!

    var body: some View {
        Form {
            Section {
                Label("Open Fastmail's API tokens page", systemImage: "1.circle.fill")
                Link(destination: Self.tokensPage) {
                    Label("Open Fastmail settings", systemImage: "arrow.up.forward.app")
                }
                Label("Make a new token with only Masked Email ticked, and copy it", systemImage: "2.circle.fill")
                Label("Paste it here and press Turn on", systemImage: "3.circle.fill")
            } footer: {
                Text("Sign in with Fastmail doesn't include Masked Email yet, so we ask for this once. The token can only make and change masked addresses: it can't read or send your mail.")
            }
            Section {
                SecureField("Masked Email token", text: $token)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit { Task { await turnOn() } }
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
                Button { Task { await turnOn() } } label: {
                    Label(working ? "Checking" : "Turn on", systemImage: "theatermasks.fill")
                }
                .disabled(working || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Kept in your Keychain, and in iCloud Keychain so your other devices don't ask again.")
            }
        }
        .formStyle(.grouped)
        .sheetHeader("Turn on Masked Email", icon: "theatermasks.fill", tint: .indigo,
                     blurb: "A private address for each website, delivered to your inbox. Turn any of them off when the spam starts.")
        .navigationTitle("Masked Email")
    }

    private func turnOn() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let list = try await MaskedKey.turnOn(state, token: token)
            token = ""
            problem = nil
            done(list)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// Makes a new masked address: a note to remember it by, and the website it's for.
struct NewMaskedView: View {
    let client: JMAPClient
    let made: (MaskedAddress) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var website = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("What it's for, such as Netflix", text: $note)
                TextField("Website (optional)", text: $website)
                    #if os(iOS)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Text("Fastmail makes a new random address that delivers to your inbox. You can turn it off any time.")
                    .font(.caption).foregroundStyle(.secondary)
                if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            }
            .formStyle(.grouped)
            .sheetHeader("New masked address", icon: "wand.and.stars", tint: .indigo,
                         blurb: "Fastmail makes the address, and we copy it for you.")
            .navigationTitle("New masked address")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        working = true
                        Task {
                            do {
                                made(try await client.newMaskedAddress(description: note, website: website))
                                dismiss()
                            } catch { problem = MaskedEmailView.explain(error) }
                            working = false
                        }
                    } label: { Label(working ? "Making" : "Make and copy", systemImage: "wand.and.stars") }
                    .disabled(working || note.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 280)
        #endif
    }
}
