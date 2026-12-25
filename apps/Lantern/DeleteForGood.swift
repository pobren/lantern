// Delete for good (George, community, 25 Dec 2026): Delete on something already in the Bin used to say "That
// conversation is already in the bin" and stop, so there was no way to get rid of an email from the app. Now it asks,
// then deletes it for good. Empty Bin and Empty Spam clear a whole folder, from the bar above the list or the folder's
// menu in the sidebar. Both ask first, because the server can't bring the emails back.

import SwiftUI

/// What's waiting for a yes before it's deleted for good.
enum ForGood: Identifiable {
    case conversations([Item])
    case folder(Mailbox, account: String)

    var id: String {
        switch self {
        case .conversations(let items): return "c:" + items.map(\.id).joined(separator: ",")
        case .folder(let box, let account): return "f:" + account + "/" + box.id
        }
    }

    var question: String {
        switch self {
        case .conversations(let items):
            return items.count == 1 ? String(localized: "Delete this conversation for good?")
                : String(localized: "Delete \(items.count) conversations for good?")
        case .folder(let box, _):
            return String(localized: "Empty \(box.name)?")
        }
    }

    var button: String {
        switch self {
        case .conversations: return String(localized: "Delete for good")
        case .folder(let box, _): return String(localized: "Empty \(box.name)")
        }
    }

    var warning: String {
        switch self {
        case .conversations: return String(localized: "It's already in the Bin. Once it's gone you can't get it back.")
        case .folder: return String(localized: "Every email in it will be deleted. Once they're gone you can't get them back.")
        }
    }
}

extension Store {
    func confirm(_ ask: ForGood) async {
        switch ask {
        case .conversations(let items): await deleteForGood(items)
        case .folder(let box, let account):
            guard let s = state(id: account) else { return }
            await empty(box, in: s)
        }
    }

    /// Bin and Spam can be emptied.
    func canEmpty(_ box: Mailbox) -> Bool { box.role == "trash" || box.role == "junk" }

    /// Asks before emptying a folder.
    func askToEmpty(_ box: Mailbox, in s: AccountState) { forGood = .folder(box, account: s.id) }
}

/// Asks before anything is deleted for good. Sits on the main window, so every Delete (button, swipe, key, menu) gets it.
struct ForGoodQuestion: ViewModifier {
    @EnvironmentObject var store: Store

    func body(content: Content) -> some View {
        content.confirmationDialog(store.forGood?.question ?? "",
                                   isPresented: Binding(get: { store.forGood != nil }, set: { if !$0 { store.forGood = nil } }),
                                   titleVisibility: .visible, presenting: store.forGood) { ask in
            Button(role: .destructive) { Task { await store.confirm(ask) } } label: { Label(ask.button, systemImage: "trash.slash") }
            Button("Cancel", role: .cancel) {}
        } message: { ask in
            Text(ask.warning)
        }
    }
}

/// Above the list in the Bin or Spam: an Empty button, the way Fastmail's web app has one.
struct EmptyFolderBar: View {
    @EnvironmentObject var store: Store

    var body: some View {
        if let shown = store.shownBox, store.canEmpty(shown.box), !store.list.isEmpty, !store.selecting,
           store.search.trimmingCharacters(in: .whitespaces).isEmpty {
            HStack(spacing: 8) {
                Image(systemName: shown.box.role == "junk" ? "xmark.bin" : "trash").foregroundStyle(.secondary)
                Text(shown.box.role == "junk" ? String(localized: "Spam stays here until you empty it or your server clears it.")
                     : String(localized: "Deleted emails stay here until you empty it or your server clears it."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(role: .destructive) { store.askToEmpty(shown.box, in: shown.state) } label: {
                    Label(String(localized: "Empty \(shown.box.name)"), systemImage: "trash.slash")
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Look.accent.opacity(0.06))
        }
    }
}
