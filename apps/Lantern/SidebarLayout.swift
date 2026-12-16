import SwiftUI

/// Your own sidebar (Chris W.'s community idea, 16 Dec 2026): hide Contacts, Calendar or Newsletters, hide folders and
/// labels you never open, and put folders and labels in the order you like. Kept on this device only, so nothing
/// changes in Fastmail or on your other devices. Hidden folders still show in Move to and search.
@MainActor
final class SidebarLayout: ObservableObject {
    static let shared = SidebarLayout()
    private let d = UserDefaults.standard

    /// "contacts", "calendar". (Newsletters keeps its own switch, NewslettersModel.key.)
    @Published var hiddenPlaces: Set<String> { didSet { d.set(Array(hiddenPlaces), forKey: "sidebarHiddenPlaces") } }
    /// "<account id>/<mailbox id>"
    @Published var hiddenFolders: Set<String> { didSet { d.set(Array(hiddenFolders), forKey: "sidebarHiddenFolders") } }
    /// Label keywords.
    @Published var hiddenLabels: Set<String> { didSet { d.set(Array(hiddenLabels), forKey: "sidebarHiddenLabels") } }
    /// Your own order: "<account id>/<parent id or top>" to mailbox ids, and label keywords.
    @Published var folderOrder: [String: [String]] { didSet { d.set(folderOrder, forKey: "sidebarFolderOrder") } }
    @Published var labelOrder: [String] { didSet { d.set(labelOrder, forKey: "sidebarLabelOrder") } }

    private init() {
        hiddenPlaces = Set(d.stringArray(forKey: "sidebarHiddenPlaces") ?? [])
        hiddenFolders = Set(d.stringArray(forKey: "sidebarHiddenFolders") ?? [])
        hiddenLabels = Set(d.stringArray(forKey: "sidebarHiddenLabels") ?? [])
        folderOrder = (d.dictionary(forKey: "sidebarFolderOrder") as? [String: [String]]) ?? [:]
        labelOrder = d.stringArray(forKey: "sidebarLabelOrder") ?? []
    }

    func shows(_ place: String) -> Bool { !hiddenPlaces.contains(place) }
    func setShows(_ place: String, _ on: Bool) { if on { hiddenPlaces.remove(place) } else { hiddenPlaces.insert(place) } }

    func isHidden(_ box: Mailbox, account: String) -> Bool { hiddenFolders.contains(account + "/" + box.id) }
    func setHidden(_ box: Mailbox, account: String, _ hide: Bool) {
        guard box.role != "inbox" else { return }
        let k = account + "/" + box.id
        if hide { hiddenFolders.insert(k) } else { hiddenFolders.remove(k) }
    }

    /// Whether you've put any of an account's folders in your own order.
    var hasOwnOrder: Bool { !folderOrder.isEmpty || !labelOrder.isEmpty }

    /// Puts folders that share a parent in your order. Folders you haven't moved keep the server's order after them.
    func arrange(_ boxes: [Mailbox], account: String, parent: String?) -> [Mailbox] {
        guard let own = folderOrder[account + "/" + (parent ?? "top")], !own.isEmpty else { return boxes }
        let place = Dictionary(own.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return boxes.enumerated().sorted { a, b in
            (place[a.element.id] ?? Int.max, a.offset) < (place[b.element.id] ?? Int.max, b.offset)
        }.map(\.element)
    }

    /// Moves a folder one place up (-1) or down (+1) among the folders beside it.
    func move(_ box: Mailbox, by step: Int, in s: AccountState) {
        let siblings = s.tree.filter { $0.box.parentId == box.parentId }.map(\.box.id)
        guard let i = siblings.firstIndex(of: box.id), siblings.indices.contains(i + step) else { return }
        var ids = siblings
        ids.swapAt(i, i + step)
        folderOrder[s.id + "/" + (box.parentId ?? "top")] = ids
    }

    func canMove(_ box: Mailbox, by step: Int, in s: AccountState) -> Bool {
        let siblings = s.tree.filter { $0.box.parentId == box.parentId }.map(\.box.id)
        guard let i = siblings.firstIndex(of: box.id) else { return false }
        return siblings.indices.contains(i + step)
    }

    func arrangeLabels(_ keys: [String]) -> [String] {
        guard !labelOrder.isEmpty else { return keys }
        let place = Dictionary(labelOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return keys.enumerated().sorted { a, b in
            (place[a.element] ?? Int.max, a.offset) < (place[b.element] ?? Int.max, b.offset)
        }.map(\.element)
    }

    func moveLabel(_ k: String, by step: Int, among keys: [String]) {
        var ids = arrangeLabels(keys)
        guard let i = ids.firstIndex(of: k), ids.indices.contains(i + step) else { return }
        ids.swapAt(i, i + step)
        labelOrder = ids
    }

    func setLabelHidden(_ k: String, _ hide: Bool) { if hide { hiddenLabels.insert(k) } else { hiddenLabels.remove(k) } }

    /// Back to the server's order, everything shown.
    func reset() {
        hiddenPlaces = []; hiddenFolders = []; hiddenLabels = []; folderOrder = [:]; labelOrder = []
    }
}

/// Settings, Appearance: what the sidebar shows and in what order.
struct SidebarSettings: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var layout = SidebarLayout.shared
    @ObservedObject private var book = LabelBook.shared
    @AppStorage(NewslettersModel.key) private var newsletterManager = true

    var body: some View {
        Section {
            if store.accounts.contains(where: { $0.client.canContacts }) {
                Toggle(isOn: Binding(get: { layout.shows("contacts") }, set: { layout.setShows("contacts", $0) })) {
                    Label("Contacts", systemImage: "person.2")
                }
            }
            if store.accounts.contains(where: CalendarModel.supports) {
                Toggle(isOn: Binding(get: { layout.shows("calendar") }, set: { layout.setShows("calendar", $0) })) {
                    Label("Calendar", systemImage: "calendar")
                }
            }
            Toggle(isOn: $newsletterManager) { Label("Newsletters", systemImage: "newspaper") }
        } header: { Text("Show in the sidebar") } footer: {
            Text("Use another app for your calendar or contacts? Turn them off here to keep the sidebar tidy.")
        }
        ForEach(store.accounts) { s in
            Section {
                ForEach(s.tree) { entry in
                    if entry.box.role != "inbox" {
                        ArrangeRow(name: entry.box.name, icon: entry.box.icon, depth: entry.depth,
                                   shown: !layout.isHidden(entry.box, account: s.id),
                                   toggle: { layout.setHidden(entry.box, account: s.id, !$0) },
                                   up: layout.canMove(entry.box, by: -1, in: s) ? { layout.move(entry.box, by: -1, in: s) } : nil,
                                   down: layout.canMove(entry.box, by: 1, in: s) ? { layout.move(entry.box, by: 1, in: s) } : nil)
                    }
                }
            } header: {
                Text(store.accounts.count > 1 ? String(localized: "Folders in \(s.account.label)") : String(localized: "Folders"))
            }
        }
        if !book.all.isEmpty {
            Section("Labels") {
                let keys = book.all
                ForEach(Array(keys.enumerated()), id: \.element) { i, k in
                    ArrangeRow(name: book.name(k), icon: "tag.fill", depth: MailLabels.depth(k),
                               shown: !layout.hiddenLabels.contains(k),
                               toggle: { layout.setLabelHidden(k, !$0) },
                               up: i > 0 ? { layout.moveLabel(k, by: -1, among: keys) } : nil,
                               down: i < keys.count - 1 ? { layout.moveLabel(k, by: 1, among: keys) } : nil)
                }
            }
        }
        Section {
            Button { layout.reset(); newsletterManager = true } label: { Label("Use the server's order and show everything", systemImage: "arrow.counterclockwise") }
                .disabled(!layout.hasOwnOrder && layout.hiddenPlaces.isEmpty && layout.hiddenFolders.isEmpty && layout.hiddenLabels.isEmpty)
        } footer: {
            Text("Folders follow the order you set in Fastmail or your provider, until you move them here. This only changes this device. Hidden folders still show in Move to and in search.")
        }
    }
}

/// One folder or label in Sidebar settings: an eye to show or hide it, and arrows to move it.
private struct ArrangeRow: View {
    let name: String
    let icon: String
    let depth: Int
    let shown: Bool
    let toggle: (Bool) -> Void
    let up: (() -> Void)?
    let down: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Button { toggle(!shown) } label: {
                Image(systemName: shown ? "eye" : "eye.slash")
                    .foregroundStyle(shown ? Look.accent : Color.secondary)
                    .frame(width: 24)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(shown ? String(localized: "Hide \(name)") : String(localized: "Show \(name)"))
            Label(name, systemImage: icon)
                .lineLimit(1)
                .foregroundStyle(shown ? .primary : .secondary)
                .padding(.leading, CGFloat(depth) * 14)
            Spacer()
            Button { up?() } label: { Image(systemName: "arrow.up") }
                .buttonStyle(.borderless).disabled(up == nil)
                .accessibilityLabel(String(localized: "Move \(name) up"))
            Button { down?() } label: { Image(systemName: "arrow.down") }
                .buttonStyle(.borderless).disabled(down == nil)
                .accessibilityLabel(String(localized: "Move \(name) down"))
        }
    }
}
