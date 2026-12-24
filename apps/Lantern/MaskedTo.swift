// Masked Email beside the To address (Alister, 24 Dec 2026): when an email was sent to one of your Fastmail masked
// addresses, the reading pane shows what you made it for (its description), as Fastmail's own web app does. If you
// saved the website it was for, it also says whether the sender matches, and warns when it doesn't, with a button to
// turn the address off. That's the "the from and the to are matched, and not hijacked" check.
//
// Uses the same Masked Email list as the Masked Email screen: the account's own sign in when it includes Masked Email,
// or the separate Masked Email token from Turn on (Sign in with Fastmail can't include it yet). Without either, nothing
// shows and nothing is asked.

import SwiftUI

/// Every account's masked addresses, by address, fetched once and kept for a while so opening emails stays quick.
@MainActor
final class MaskedBook: ObservableObject {
    static let shared = MaskedBook()

    /// Account id to (address in lower case to masked address).
    @Published private(set) var byAccount: [String: [String: MaskedAddress]] = [:]
    private var fetched: [String: Date] = [:]
    private var loading: Set<String> = []
    /// Refetched after this long, so a description changed in Fastmail shows up the same day.
    private let keep: TimeInterval = 15 * 60

    func find(_ address: String, account: String) -> MaskedAddress? {
        byAccount[account]?[address.lowercased()]
    }

    /// The masked addresses that this email was sent to, in To and Cc order.
    func masked(in email: Email, account: String) -> [MaskedAddress] {
        var seen = Set<String>()
        return ((email.to ?? []) + (email.cc ?? [])).compactMap { a in
            guard seen.insert(a.email.lowercased()).inserted else { return nil }
            return find(a.email, account: account)
        }
    }

    /// Keeps a list the Masked Email screen has just read or changed, so the reading pane agrees with it at once.
    func store(_ list: [MaskedAddress], account: String) {
        var map: [String: MaskedAddress] = [:]
        for m in list where m.state != "deleted" { map[m.email.lowercased()] = m }
        byAccount[account] = map
        fetched[account] = Date()
    }

    func changed(_ m: MaskedAddress, account: String) {
        if m.state == "deleted" { byAccount[account]?[m.email.lowercased()] = nil }
        else { byAccount[account]?[m.email.lowercased()] = m }
    }

    /// The client that can read this account's masked addresses, if any: the separate token first, then the sign in.
    static func client(for s: AccountState) async -> JMAPClient? {
        if let key = MaskedKey.token(s) { return MaskedKey.client(key) }
        if s.client.session == nil { _ = try? await s.client.connect() }
        return s.client.canMasked ? s.client : nil
    }

    /// Fetches the account's list when it hasn't been fetched lately. Quiet: any problem just means nothing shows.
    func refresh(_ s: AccountState, force: Bool = false) async {
        let id = s.id
        if !force, let at = fetched[id], Date().timeIntervalSince(at) < keep { return }
        guard !loading.contains(id) else { return }
        loading.insert(id)
        defer { loading.remove(id) }
        guard let c = await Self.client(for: s) else {
            fetched[id] = Date()
            return
        }
        if let list = try? await c.maskedAddresses() { store(list, account: id) } else { fetched[id] = Date() }
    }

    /// Turns a masked address off (mail to it goes to the bin), from the warning in the reading pane.
    func turnOff(_ m: MaskedAddress, _ s: AccountState) async throws {
        guard let c = await Self.client(for: s) else { throw JMAPError.missing("Masked Email") }
        try await c.setMaskedState(m.id, "disabled")
        var off = m
        off.state = "disabled"
        changed(off, account: s.id)
    }

    // MARK: Does the sender match the site?

    /// "hostplus.com.au" from "https://www.hostplus.com.au" or "membercomms@ecomms.hostplus.com.au".
    nonisolated static func site(_ text: String) -> String {
        var t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = t.lastIndex(of: "@") { t = String(t[t.index(after: at)...]) }
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
        if let slash = t.firstIndex(where: { $0 == "/" || $0 == ":" || $0 == "?" || $0 == "#" }) { t = String(t[..<slash]) }
        let parts = t.split(separator: ".").map(String.init)
        guard parts.count > 2 else { return t }
        // Keep three labels for country endings such as .co.uk and .com.au, two for the rest.
        let second = parts[parts.count - 2]
        let short = ["co", "com", "org", "net", "ac", "gov", "edu", "ltd", "plc", "ne", "or", "go", "gv"]
        let keep = (parts.last!.count == 2 && short.contains(second)) ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    /// Whether the sender's address belongs to the site the masked address was made for. Nil when no site was saved.
    nonisolated static func matches(sender: String, forDomain: String?) -> Bool? {
        guard let f = forDomain?.trimmingCharacters(in: .whitespaces), !f.isEmpty else { return nil }
        return site(sender) == site(f)
    }
}

/// Under the To line: what the masked address is for, and whether the sender matches the site it was made for.
struct MaskedToNote: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var book = MaskedBook.shared
    let email: Email
    let account: Account
    @State private var confirming: MaskedAddress?
    @State private var problem: String?

    var body: some View {
        let found = book.masked(in: email, account: account.id)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(found) { m in note(m) }
            if let problem {
                Text(problem).font(Look.size(11.5)).foregroundStyle(.secondary)
            }
        }
        .task(id: account.id) {
            if let s = store.state(for: account) { await book.refresh(s) }
        }
        .confirmationDialog("Turn off this masked address?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { m in
            Button(role: .destructive) { Task { await turnOff(m) } } label: { Label("Turn off", systemImage: "nosign") }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("Mail to \(m.email) will go straight to the bin. You can turn it back on in Masked Email.")
        }
    }

    @ViewBuilder private func note(_ m: MaskedAddress) -> some View {
        let named = !(m.description ?? "").isEmpty
        HStack(spacing: 6) {
            Image(systemName: "theatermasks.fill").foregroundStyle(.indigo)
            (named ? Text("Masked email:") + Text(verbatim: " " + (m.description ?? "")).fontWeight(.semibold) : Text("Masked email"))
            if m.state == "disabled" { Text("(off)").foregroundStyle(.secondary) }
        }
        .font(Look.size(12.5))
        .lineLimit(1)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.indigo.opacity(0.1)))
        .help(m.email)
        .accessibilityElement(children: .combine)

        switch MaskedBook.matches(sender: email.sender.email, forDomain: m.forDomain) {
        case .some(true):
            Label { Text("Sent from \(MaskedBook.site(email.sender.email)), the site you made it for") }
                icon: { Image(systemName: "checkmark.seal.fill") }
                .font(Look.size(11.5)).foregroundStyle(.green)
        case .some(false):
            VStack(alignment: .leading, spacing: 4) {
                Label { Text("You made this address for \(MaskedBook.site(m.forDomain ?? "")), but this email came from \(MaskedBook.site(email.sender.email)).") }
                    icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .fixedSize(horizontal: false, vertical: true)
                if m.state != "disabled" {
                    Button { confirming = m } label: { Label("Turn off this address", systemImage: "nosign") }
                        .buttonStyle(.borderless)
                }
            }
            .font(Look.size(11.5)).foregroundStyle(.orange)
        case .none:
            EmptyView()
        }
    }

    private func turnOff(_ m: MaskedAddress) async {
        guard let s = store.state(for: account) else { return }
        do {
            try await book.turnOff(m, s)
            problem = nil
        } catch {
            problem = MaskedEmailView.explain(error)
        }
    }
}
