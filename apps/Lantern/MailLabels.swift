// Labels kept on the server as keywords (Faisal on the community, 12 Dec 2026: "Support JMAP labels (aka keywords)").
//
// JMAP has no standard for labels, so we store them exactly as Bulwark (Stalwart's webmail) does, so a label added in
// one app shows in the other:
// - A label is the keyword "$label:<id>" on each email. The id is the name in lower case with anything other than
//   a to z, 0 to 9, _ and - turned into a dash ("Q3 Invoices" is "$label:q3-invoices").
// - A slash nests labels: "$label:work/clients" sits under "$label:work".
// - Bulwark's older "$color:<id>" form is read too, and Thunderbird's five starter tags ($label1 to $label5) show
//   with their names.
// - Names and colours are kept on this device, as Bulwark does. A label found on mail with no name here gets one
//   made from its id, so labels show up on a new device with nothing to set up.
//
// These are separate from Fastmail's own labels, which are folders an email can sit in more than once (the Labels
// setting); those still show under "Fastmail labels" in the same picker.

import SwiftUI

enum MailLabels {
    /// Marks a label being dragged from the sidebar, so an email row can tell it from a dragged email.
    static let dragPrefix = "jclabel:"
    static let prefix = "$label:"
    static let legacyPrefix = "$color:"
    /// Stalwart keeps keywords up to 128 bytes; Bulwark keeps ids well under that.
    static let maxIdLength = 100

    /// Thunderbird's starter tags and the names it shows for them.
    static let thunderbird: [String: String] = [
        "$label1": "Important", "$label2": "Work", "$label3": "Personal", "$label4": "To Do", "$label5": "Later",
    ]

    static func isLabel(_ keyword: String) -> Bool {
        (keyword.hasPrefix(prefix) && keyword.count > prefix.count) ||
        (keyword.hasPrefix(legacyPrefix) && keyword.count > legacyPrefix.count) ||
        thunderbird[keyword] != nil
    }

    /// The id inside a Bulwark keyword ("work/clients"), or nil for Thunderbird's.
    static func id(_ keyword: String) -> String? {
        if keyword.hasPrefix(prefix) { return String(keyword.dropFirst(prefix.count)) }
        if keyword.hasPrefix(legacyPrefix) { return String(keyword.dropFirst(legacyPrefix.count)) }
        return nil
    }

    /// The labels on an email, as keywords.
    static func on(_ e: Email) -> [String] {
        (e.keywords ?? [:]).filter { $0.value && isLabel($0.key) }.map(\.key).sorted()
    }

    /// One level of an id, made the way Bulwark makes it.
    static func slug(_ name: String) -> String {
        var out = ""
        for ch in name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            let ok = ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
            if ok { out.append(ch) } else if out.last != "-" { out.append("-") }
        }
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// The keyword for a new label. "Work/Clients" nests Clients under Work. Names with nothing left once made safe
    /// (such as ones in Cyrillic or Chinese) get "tag-" and a short code, as Bulwark does.
    static func keyword(for name: String) -> String? {
        let levels = name.split(separator: "/").map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !levels.isEmpty else { return nil }
        let ids = levels.map { level -> String in
            let s = slug(level)
            guard s.isEmpty else { return s }
            // Steady from one launch to the next (Swift's own hashValue changes every launch).
            let code = level.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) ^ $1.value }
            return "tag-" + String(code, radix: 36)
        }
        let id = String(ids.joined(separator: "/").prefix(maxIdLength))
        return id.isEmpty ? nil : prefix + id
    }

    /// The name to show when this device has none: "q3-invoices" is "Q3 invoices"; a nested one shows its own level.
    static func madeName(_ keyword: String) -> String {
        if let tb = thunderbird[keyword] { return NSLocalizedString(tb, comment: "") }
        let id = id(keyword) ?? keyword
        let level = id.split(separator: "/").last.map(String.init) ?? id
        let words = level.split(whereSeparator: { $0 == "-" || $0 == "_" }).joined(separator: " ")
        guard let first = words.first else { return level }
        return first.uppercased() + words.dropFirst()
    }

    /// How deep a label sits ("work/clients" is 1).
    static func depth(_ keyword: String) -> Int {
        max(0, (id(keyword)?.split(separator: "/").count ?? 1) - 1)
    }

    /// The colours a label can take, in the order the picker shows them.
    static let colours: [(name: String, colour: Color)] = [
        ("Blue", Color(red: 0.18, green: 0.36, blue: 0.83)), ("Green", Color(red: 0.13, green: 0.59, blue: 0.33)),
        ("Orange", Color(red: 0.93, green: 0.49, blue: 0.10)), ("Red", Color(red: 0.86, green: 0.20, blue: 0.22)),
        ("Purple", Color(red: 0.52, green: 0.31, blue: 0.80)), ("Teal", Color(red: 0.07, green: 0.58, blue: 0.62)),
        ("Pink", Color(red: 0.86, green: 0.27, blue: 0.56)), ("Grey", Color(red: 0.45, green: 0.47, blue: 0.52)),
    ]

    /// Thunderbird's own colours for its starter tags; everything else starts with a colour picked from its id.
    private static let thunderbirdColour = ["$label1": 3, "$label2": 2, "$label3": 1, "$label4": 0, "$label5": 4]

    static func startColour(_ keyword: String) -> Int {
        if let c = thunderbirdColour[keyword] { return c }
        let sum = keyword.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return sum % colours.count
    }
}

/// The labels this device knows about: ones made here, ones seen on mail, and the names and colours chosen for them.
@MainActor
final class LabelBook: ObservableObject {
    static let shared = LabelBook()
    private static let knownKey = "mailLabels.known", namesKey = "mailLabels.names", coloursKey = "mailLabels.colours"

    @Published private(set) var known: Set<String> = Set(UserDefaults.standard.stringArray(forKey: LabelBook.knownKey) ?? [])
    @Published private(set) var names: [String: String] = (UserDefaults.standard.dictionary(forKey: LabelBook.namesKey) as? [String: String]) ?? [:]
    @Published private(set) var colourChoices: [String: Int] = (UserDefaults.standard.dictionary(forKey: LabelBook.coloursKey) as? [String: Int]) ?? [:]

    private func save() {
        UserDefaults.standard.set(Array(known).sorted(), forKey: Self.knownKey)
        UserDefaults.standard.set(names, forKey: Self.namesKey)
        UserDefaults.standard.set(colourChoices, forKey: Self.coloursKey)
    }

    func name(_ keyword: String) -> String { names[keyword] ?? MailLabels.madeName(keyword) }
    /// The whole path for menus and search: "Work / Clients".
    func fullName(_ keyword: String) -> String {
        guard let id = MailLabels.id(keyword), id.contains("/") else { return name(keyword) }
        var parts: [String] = []
        var path = ""
        for level in id.split(separator: "/") {
            path = path.isEmpty ? String(level) : path + "/" + level
            parts.append(name(MailLabels.prefix + path))
        }
        return parts.joined(separator: " / ")
    }
    func colourIndex(_ keyword: String) -> Int { colourChoices[keyword] ?? MailLabels.startColour(keyword) }
    func colour(_ keyword: String) -> Color { MailLabels.colours[colourIndex(keyword) % MailLabels.colours.count].colour }

    /// Every known label, parents before their children, in name order.
    var all: [String] {
        var keys = known
        // A nested label always shows its parents, even if none of your mail has the parent itself.
        for k in known { if let id = MailLabels.id(k), id.contains("/") {
            var path = ""
            for level in id.split(separator: "/").dropLast() { path = path.isEmpty ? String(level) : path + "/" + level; keys.insert(MailLabels.prefix + path) }
        } }
        return keys.sorted { fullName($0).localizedStandardCompare(fullName($1)) == .orderedAscending }
    }

    /// Remembers any labels on emails that have just been shown.
    func saw(_ emails: [Email]) {
        var found = known
        for e in emails { for k in MailLabels.on(e) { found.insert(k) } }
        if found != known { known = found; save() }
    }

    func add(_ keyword: String, name: String?) {
        known.insert(keyword)
        if let name, !name.isEmpty, name != MailLabels.madeName(keyword) { names[keyword] = name.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespaces) } }
        save()
    }

    func setColour(_ keyword: String, _ index: Int) { colourChoices[keyword] = index; save() }

    func forget(_ keyword: String) {
        known.remove(keyword); names.removeValue(forKey: keyword); colourChoices.removeValue(forKey: keyword); save()
    }

    /// After a rename: the new keyword takes the old one's colour and the new name.
    func moved(_ old: String, to new: String, name: String) {
        let c = colourChoices[old]
        forget(old)
        known.insert(new)
        names[new] = name
        if let c { colourChoices[new] = c }
        save()
    }
}

extension Store {
    /// Adds or takes off a label on the whole conversation.
    func setMailLabel(_ item: Item, _ keyword: String, on: Bool) async {
        guard let s = state(for: item.account) else { return }
        var thread = (try? await s.client.thread(item.email.threadId)) ?? []
        if thread.isEmpty { thread = [item.email] }
        let ids = Set(thread.filter { ($0.keywords?[keyword] == true) != on }.map(\.id)).union([item.email.id])
        replace(account: item.account, ids: ids) { $0.with(keyword: keyword, on: on) }
        if on { LabelBook.shared.add(keyword, name: nil) }
        await apply(Dictionary(uniqueKeysWithValues: ids.map { ($0, ["keywords/\(keyword)": on ? true as Any : NSNull() as Any] as [String: Any]) }), in: s)
    }

    /// Renames a label: every email with it gets the new keyword and loses the old one, in every account.
    /// Returns how many emails changed.
    @discardableResult
    func renameMailLabel(_ old: String, to name: String) async -> Int {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return 0 }
        // Keep the label where it sits: renaming "Clients" under Work stays under Work.
        var newKeyword: String?
        if let id = MailLabels.id(old), let slash = id.lastIndex(of: "/"), !trimmed.contains("/") {
            newKeyword = MailLabels.keyword(for: String(id[..<slash]) + "/" + trimmed)
        } else {
            newKeyword = MailLabels.keyword(for: trimmed)
        }
        guard let new = newKeyword else { return 0 }
        if new == old {
            // Only the shown name changes; the keyword on the emails stays the same.
            LabelBook.shared.add(old, name: trimmed)
            return 0
        }
        let changed = await swapKeyword(old, for: new)
        LabelBook.shared.moved(old, to: new, name: trimmed.split(separator: "/").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? trimmed)
        if smartFolder?.search == "label:" + Self.labelSearchValue(old) { smartFolder = nil; search = "" }
        await reloadList(quietly: true)
        return changed
    }

    /// Takes a label off every email in every account, then forgets it.
    @discardableResult
    func deleteMailLabel(_ keyword: String) async -> Int {
        let changed = await swapKeyword(keyword, for: nil)
        LabelBook.shared.forget(keyword)
        if smartFolder?.search == "label:" + Self.labelSearchValue(keyword) { smartFolder = nil; search = "" }
        await reloadList(quietly: true)
        return changed
    }

    /// Finds every email with one keyword and swaps it for another (or just takes it off), a few hundred at a time.
    private func swapKeyword(_ old: String, for new: String?) async -> Int {
        var count = 0
        for s in accounts {
            for _ in 0..<40 {
                guard let found = try? await s.client.emails(filter: ["hasKeyword": old], limit: 250, collapseThreads: false),
                      !found.isEmpty else { break }
                var patches: [String: [String: Any]] = [:]
                for e in found {
                    var p: [String: Any] = ["keywords/\(old)": NSNull()]
                    if let new { p["keywords/\(new)"] = true }
                    patches[e.id] = p
                }
                replace(account: s.account, ids: Set(patches.keys)) { e in
                    let gone = e.with(keyword: old, on: false)
                    return new.map { gone.with(keyword: $0, on: true) } ?? gone
                }
                await apply(patches, in: s)
                count += found.count
                if found.count < 250 { break }
            }
        }
        return count
    }

    /// What goes after "label:" in search: the Bulwark id, or the whole keyword for Thunderbird's.
    nonisolated static func labelSearchValue(_ keyword: String) -> String { MailLabels.id(keyword) ?? keyword }

    /// Opens a label from the sidebar: a search for it across all mail.
    func openMailLabel(_ keyword: String) async {
        let value = Self.labelSearchValue(keyword)
        let f = SmartFolder(id: "label:" + keyword, name: LabelBook.shared.fullName(keyword), search: "label:" + value)
        await openSmart(f)
    }

    /// Adds or takes off a label on every picked conversation. On if any of them doesn't have it yet.
    func bulkMailLabel(_ keyword: String) async {
        let items = pickedItems
        let on = items.contains { $0.email.keywords?[keyword] != true }
        for item in items { await setMailLabel(item, keyword, on: on) }
        endSelecting()
    }
}

/// A label as a small coloured capsule, for the list and the open email.
struct LabelChip: View {
    @ObservedObject private var book = LabelBook.shared
    /// Raised when the row is selected (white text on the accent colour): the chip turns white so it stays readable
    /// (Paul, 13 Dec 2026: "hard to see labels with dark blue background").
    @Environment(\.backgroundProminence) private var prominence
    let keyword: String
    var small = false

    var body: some View {
        let c = book.colour(keyword)
        let onSelected = prominence == .increased
        Text(book.name(keyword))
            .font(Look.size(small ? 10.5 : 11.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(onSelected ? Color.white : c)
            .padding(.horizontal, small ? 6 : 8).padding(.vertical, small ? 1.5 : 3)
            .background(Capsule().fill(onSelected ? Color.white.opacity(0.25) : c.opacity(0.14)))
            .overlay(Capsule().strokeBorder(onSelected ? Color.white.opacity(0.6) : Color.clear, lineWidth: 0.5))
            .accessibilityLabel(String(localized: "Label \(book.name(keyword))"))
    }
}

/// Rename, colour and delete for one label, from the sidebar or the picker. The questions they ask hang off the
/// window itself (labelEditing()), because an alert on a sidebar section never showed on the Mac (Paul, 13 Dec 2026).
@MainActor
final class LabelEditor: ObservableObject {
    static let shared = LabelEditor()
    @Published var renaming: String?
    @Published var newName = ""
    @Published var deleting: String?
    /// Open label pickers. While one is open it asks the questions, not the window behind it.
    @Published var pickersOpen = 0

    func rename(_ keyword: String) { newName = LabelBook.shared.name(keyword); renaming = keyword }
}

/// The Rename, Colour and Delete label choices, for a context menu or a ••• menu.
struct LabelEditChoices: View {
    @ObservedObject private var book = LabelBook.shared
    let keyword: String

    var body: some View {
        if MailLabels.id(keyword) != nil {
            Button { LabelEditor.shared.rename(keyword) } label: { Label("Rename label", systemImage: "pencil") }
        }
        Menu {
            ForEach(MailLabels.colours.indices, id: \.self) { i in
                Button { book.setColour(keyword, i) } label: {
                    Label(LocalizedStringKey(MailLabels.colours[i].name), systemImage: book.colourIndex(keyword) == i ? "checkmark.circle.fill" : "circle.fill")
                }
            }
        } label: { Label("Colour", systemImage: "paintpalette") }
        Button { SidebarLayout.shared.setLabelHidden(keyword, true) } label: { Label("Hide from sidebar", systemImage: "eye.slash") }
        Button(role: .destructive) { LabelEditor.shared.deleting = keyword } label: { Label("Delete label", systemImage: "trash") }
    }
}

private struct LabelEditing: ViewModifier {
    @EnvironmentObject var store: Store
    let inPicker: Bool
    @ObservedObject private var editor = LabelEditor.shared
    @ObservedObject private var book = LabelBook.shared

    private var active: Bool { inPicker || editor.pickersOpen == 0 }

    func body(content: Content) -> some View {
        content
            .alert("Rename label", isPresented: Binding(get: { active && editor.renaming != nil }, set: { if !$0 { editor.renaming = nil } })) {
                TextField("Name", text: $editor.newName)
                Button("Cancel", role: .cancel) { editor.renaming = nil }
                Button("Rename") {
                    if let k = editor.renaming { let n = editor.newName; Task { await store.renameMailLabel(k, to: n) } }
                    editor.renaming = nil
                }
            } message: { Text("Every email with this label gets the new name, here and in other apps such as Bulwark.") }
            .confirmationDialog(editor.deleting.map { String(localized: "Delete the label \(book.name($0))?") } ?? "",
                                isPresented: Binding(get: { active && editor.deleting != nil }, set: { if !$0 { editor.deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete label", role: .destructive) {
                    if let k = editor.deleting { Task { await store.deleteMailLabel(k) } }
                    editor.deleting = nil
                }
                Button("Cancel", role: .cancel) { editor.deleting = nil }
            } message: { Text("It comes off every email that has it. The emails themselves stay where they are.") }
    }
}

extension View {
    /// Lets this window ask the Rename and Delete label questions.
    func labelEditing(inPicker: Bool = false) -> some View { modifier(LabelEditing(inPicker: inPicker)) }
}

/// The labels on an email in a row; nothing at all when it has none.
struct LabelChips: View {
    let email: Email
    var small = false

    var body: some View {
        let keys = MailLabels.on(email)
        if !keys.isEmpty {
            HStack(spacing: 4) {
                ForEach(keys.prefix(small ? 3 : 8), id: \.self) { LabelChip(keyword: $0, small: small) }
                if small && keys.count > 3 { Text("+\(keys.count - 3)").font(.caption2).foregroundStyle(.secondary) }
            }
        }
    }
}

/// What the label picker works on: one conversation, or the ones picked in the list.
enum LabelTarget: Identifiable {
    case one(Item)
    case picked
    var id: String { if case .one(let i) = self { return i.id }; return "picked" }
}

/// Choose labels: tick or untick, search, or make a new one. Also lists Fastmail's own labels (folders) when the
/// Labels setting is on.
struct LabelPicker: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var book = LabelBook.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Store.labelsKey) private var fastmailLabels = false
    let target: LabelTarget
    @State private var find = ""
    @FocusState private var searching: Bool

    private var items: [Item] {
        switch target {
        case .one(let i): return [store.list.first { $0.id == i.id } ?? i]
        case .picked: return store.pickedItems
        }
    }

    private func has(_ keyword: String) -> Bool { !items.isEmpty && items.allSatisfy { $0.email.keywords?[keyword] == true } }

    private var shown: [String] {
        let f = find.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? book.all : book.all.filter { book.fullName($0).localizedCaseInsensitiveContains(f) }
    }

    private var newKeyword: String? {
        let f = find.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty, let k = MailLabels.keyword(for: f), !book.all.contains(k) else { return nil }
        return k
    }

    // Laid out like Gmail's "Label as" (Paul, 17 Dec 2026): a heading, a search box at the top, a tick box per label
    // with its colour, "Create" for a new name, and Done at the bottom.
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Labels").font(.headline)
                Spacer()
                Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find or make a label", text: $find)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit {
                        if let k = newKeyword { create(k) } else if let k = shown.first { toggle(k) }
                    }
                if !find.isEmpty {
                    Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.12)))
            .padding(.horizontal, 16).padding(.bottom, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if book.all.isEmpty && newKeyword == nil {
                        Text("No labels yet. Type a name above to make one.")
                            .foregroundStyle(.secondary).padding(16)
                    }
                    ForEach(shown, id: \.self) { k in
                        Button { toggle(k) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: has(k) ? "checkmark.square.fill" : "square")
                                    .font(.title3)
                                    .foregroundStyle(has(k) ? Look.accent : Color.secondary)
                                Image(systemName: "tag.fill").foregroundStyle(book.colour(k))
                                Text(find.isEmpty ? book.name(k) : book.fullName(k)).lineLimit(1)
                                    .padding(.leading, find.isEmpty ? CGFloat(MailLabels.depth(k)) * 16 : 0)
                                Spacer()
                            }
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(has(k) ? .isSelected : [])
                        .contextMenu { LabelEditChoices(keyword: k) }
                    }
                    if fastmailLabels, case .one(let item) = target {
                        Text("Fastmail labels").font(.caption).foregroundStyle(.secondary)
                            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                        ForEach(store.labels(for: item)) { entry in
                            let on = item.email.mailboxIds[entry.box.id] == true
                            Button { Task { await store.setLabel(item, entry.box, on: !on) } } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: on ? "checkmark.square.fill" : "square")
                                        .font(.title3).foregroundStyle(on ? Look.accent : Color.secondary)
                                    Image(systemName: "folder").foregroundStyle(.secondary)
                                    Text(entry.box.name).padding(.leading, CGFloat(entry.depth) * 16)
                                    Spacer()
                                }
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            if let k = newKeyword {
                Divider()
                Button { create(k) } label: {
                    Label("New label \"\(find.trimmingCharacters(in: .whitespaces))\"", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Look.accent)
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
        .labelEditing(inPicker: true)
        .onAppear { LabelEditor.shared.pickersOpen += 1; searching = true }
        .onDisappear { LabelEditor.shared.pickersOpen = max(0, LabelEditor.shared.pickersOpen - 1) }
        #if os(macOS)
        .frame(width: 320, height: 420)
        #endif
    }

    private func create(_ k: String) {
        book.add(k, name: find.trimmingCharacters(in: .whitespaces))
        toggle(k)
        find = ""
    }

    private func toggle(_ keyword: String) {
        let on = !has(keyword)
        switch target {
        case .one(let i): Task { await store.setMailLabel(store.list.first { $0.id == i.id } ?? i, keyword, on: on) }
        case .picked: Task { for item in store.pickedItems { await store.setMailLabel(item, keyword, on: on) } }
        }
    }
}

/// The Labels section of the sidebar: each label opens every email that has it.
struct LabelRows: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var book = LabelBook.shared
    @ObservedObject private var layout = SidebarLayout.shared
    let opened: () -> Void

    var body: some View {
        let shown = layout.arrangeLabels(book.all).filter { !layout.hiddenLabels.contains($0) }
        if !shown.isEmpty {
            Section("Labels") {
                ForEach(shown, id: \.self) { k in
                    let on = store.smartFolder?.id == "label:" + k
                    Button {
                        opened()
                        Task { await store.openMailLabel(k) }
                    } label: {
                        Label {
                            Text(book.name(k)).lineLimit(1)
                        } icon: {
                            Image(systemName: "tag.fill").foregroundStyle(book.colour(k))
                        }
                        .padding(.leading, CGFloat(MailLabels.depth(k)) * 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(on ? RoundedRectangle(cornerRadius: 6).fill(Look.accent.opacity(0.22)).padding(.horizontal, 10) : nil)
                    .contextMenu { LabelEditChoices(keyword: k) }
                    .swipeActions { Button { LabelEditor.shared.rename(k) } label: { Label("Rename", systemImage: "pencil") } }
                    // Drag a label onto an email in the list to add it.
                    .onDrag { NSItemProvider(object: (MailLabels.dragPrefix + k) as NSString) }
                }
            }
        }
    }
}
