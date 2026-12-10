// Keep out of the inbox (Paul, 10 Dec 2026), the extra for one tap unsubscribe.
//
// Some senders take days to stop after you unsubscribe, and some never do. "Keep out of the inbox" archives
// everything from that sender that's in the inbox now, and anything that turns up later, the moment the app sees it.
// The list is kept on this device and works with every server; Undo isn't offered for these quiet tidy ups, but
// the mail is all in Archive.

import Foundation
import SwiftUI

@MainActor
final class KeepOut: ObservableObject {
    static let shared = KeepOut()
    private let key = "keepOutOfInbox"

    @Published private(set) var senders: Set<String>

    private init() { senders = Set(UserDefaults.standard.stringArray(forKey: key) ?? []) }

    func contains(_ address: String) -> Bool { senders.contains(address.lowercased()) }

    func set(_ address: String, _ on: Bool) {
        let a = address.lowercased()
        guard !a.isEmpty else { return }
        if on { senders.insert(a) } else { senders.remove(a) }
        UserDefaults.standard.set(Array(senders).sorted(), forKey: key)
    }
}

extension Store {
    /// Archives inbox mail from senders you keep out. Runs after each inbox check.
    func sweepKeepOut(_ s: AccountState) async {
        let keep = KeepOut.shared
        guard !keep.senders.isEmpty, !isSample(s), let inbox = s.box("inbox"), let archive = s.box("archive") else { return }
        let found = s.inbox.filter { keep.contains($0.sender.email) }
        guard !found.isEmpty else { return }
        var patches: [String: [String: Any]] = [:]
        for e in found {
            // Labels stay; it only leaves the Inbox (and goes to Archive if nothing else holds it).
            let others = e.mailboxIds.keys.contains { $0 != inbox.id && $0 != archive.id }
            patches[e.id] = others ? ["mailboxIds/\(inbox.id)": NSNull()] : ["mailboxIds/\(inbox.id)": NSNull(), "mailboxIds/\(archive.id)": true]
        }
        let ids = Set(found.map(\.id))
        s.inbox.removeAll { ids.contains($0.id) }
        list.removeAll { $0.account.id == s.id && ids.contains($0.email.id) }
        await apply(patches, in: s)
    }

    /// Keep this sender out of the inbox from now on, and tidy away what's there already.
    func keepOut(_ address: String, _ on: Bool) async {
        KeepOut.shared.set(address, on)
        guard on else { return }
        for s in accounts { await sweepKeepOut(s) }
    }
}

/// The button, for the Newsletters manager and the reading pane after unsubscribing.
struct KeepOutButton: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var keep = KeepOut.shared
    let address: String

    var body: some View {
        let on = keep.contains(address)
        Button { Task { await store.keepOut(address, !on) } } label: {
            Label(on ? "Let back into the inbox" : "Keep out of the inbox", systemImage: on ? "tray.and.arrow.down" : "tray.and.arrow.up")
        }
        .help(on ? "New mail from this sender goes to the inbox again" : "Archive this sender's mail now and whenever more arrives")
    }
}
