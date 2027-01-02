// The main window, laid out the way people expect a mail app to be: folders on the left, the list of
// conversations in the middle, the open conversation on the right. On iPhone the same three columns become
// three screens you move through.

import SwiftUI
#if os(iOS)
import UIKit
#endif

struct RootView: View {
    @EnvironmentObject var store: Store
    @AppStorage(TextSize.key) private var textSize = TextSize.standard
    @Environment(\.dynamicTypeSize) private var systemTextSize
    @State private var composing: ComposeDraft?
    @State private var settings = false
    /// Contacts chosen in the sidebar: the middle and right columns show contacts instead of mail.
    @State private var contacts = false
    @StateObject private var people = ContactsModel()
    /// Newsletters chosen in the sidebar: the middle and right columns show the newsletter manager.
    @State private var newsletters = false
    @StateObject private var lists = NewslettersModel()
    /// Calendar chosen in the sidebar: the middle column shows the month and your calendars, the right the day or week.
    @State private var calendar = false
    @ObservedObject private var cal = CalendarModel.shared
    @State private var columns: NavigationSplitViewVisibility = .all
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var compact: NavigationSplitViewColumn = {
        switch Demo.screen {
        case "folders": return .sidebar
        case "email", "compose": return .detail
        default: return .content
        }
    }()

    private var sidebar: some View {
        Sidebar(compose: { composing = ComposeDraft.new(store: store) }, settings: { settings = true },
                contacts: { showContacts() }, showingContacts: $contacts,
                newsletters: { newsletters = true; contacts = false; calendar = false; compact = .content }, showingNewsletters: $newsletters,
                calendar: { openCalendar() }, showingCalendar: $calendar,
                column: $compact)
    }
    @ViewBuilder private var middle: some View {
        if calendar && !regular {
            // iPhone: the calendar itself, full screen, with Back to the folders.
            CalendarGrid(model: cal)
        } else if calendar {
            CalendarSide(model: cal, openDay: { compact = .detail })
        } else if newsletters {
            NewslettersList(model: lists)
        } else if contacts {
            ContactsList(model: people)
        } else {
            MessageList(compose: { composing = ComposeDraft.new(store: store) })
        }
    }
    /// The calendar fills the window: on Mac and iPad the folders tuck away (the button at its top left brings them
    /// back); on iPhone it opens straight on the calendar.
    private func openCalendar() {
        calendar = true; contacts = false; newsletters = false
        if regular { columns = .detailOnly; compact = .detail } else { compact = .content }
    }
    private var regular: Bool {
        #if os(iOS)
        return sizeClass != .compact
        #else
        return true
        #endif
    }
    private func showContacts() {
        newsletters = false
        calendar = false
        contacts = true
        compact = .content
    }
    @ViewBuilder private var detail: some View {
        if calendar {
            CalendarGrid(model: cal, folders: regular ? { columns = .all } : nil)
        } else if newsletters {
            NewsletterDetail(model: lists, open: { ref in
                newsletters = false
                Task { await store.show(ref) }
            })
        } else if contacts {
            ContactsDetail(model: people, compose: { address in
                var d = ComposeDraft.new(store: store)
                d.to = address
                composing = d
            }, open: { ref in
                contacts = false
                Task { await store.show(ref) }
            })
        } else if let item = store.selectedItem {
            ReadingPane(item: item, compose: { composing = $0 })
                .id(item.id)
        } else {
            Empty()
        }
    }

    /// For the App Store screenshots (launched with -JCDemo -JCScreen name): open the screen each shot shows.
    private func showScreen() async {
        let screen = Demo.screen ?? "email"
        #if os(macOS)
        // "inbox" starts with nothing open: the Mac click test (MacClickTest/MacClickTest.swift) clicks emails itself.
        let openEmail = screen != "inbox"
        // The click test starts some runs already selecting (toolbar buttons can't be clicked by a Mac UI test).
        if ProcessInfo.processInfo.arguments.contains("-JCSelecting") { store.selecting = true }
        // The folder column is see-through glass that the screenshot picture can't draw, so Mac shots show two columns.
        columns = .doubleColumn
        if ProcessInfo.processInfo.arguments.contains("-JCDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        NSLog("JCDEBUG showing \(screen), \(store.list.count) emails"); fflush(stdout)
        // A tidy, consistent window size for the Mac shots (1440 by 900 with a caption above).
        if let w = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            w.setFrame(NSRect(x: 60, y: 60, width: 1280, height: 740), display: true)
            w.makeKeyAndOrderFront(nil)
        }
        #else
        let openEmail = screen == "email" || regular
        #endif
        if openEmail { store.selection = store.list.first?.id }
        try? await Task.sleep(nanoseconds: 600_000_000)
        switch screen {
        case "compose":
            var d = ComposeDraft.new(store: store)
            d.to = "Maya Chen <maya@studio-north.example>"
            d.subject = "Re: Sketches for the spring launch"
            d.text = "Hi Maya,\n\nThe second direction is lovely. Let's go with that one, and I'll send the final copy on Thursday.\n\nThanks,\nSam" + d.text
            composing = d
        case "settings":
            settings = true
        default:
            break
        }
        #if os(macOS)
        // The screenshot workflow picks up the picture the app draws of its own window.
        guard screen != "inbox" else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        await Snapshot.save(screen)
        #endif
    }

    var body: some View {
        Group {
            if store.hasAccounts {
                Group {
                    // Screenshots start on the column the shot needs. In normal use the iPhone opens on the inbox,
                    // and tapping a folder always moves on to its conversations.
                    NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $compact) { sidebar } content: { middle } detail: { detail }
                        #if os(iOS)
                        // The columns themselves report a compact width even on iPad, so they're told the whole screen's.
                        .environment(\.wideScreen, regular)
                        #endif
                        // Redrawn when the text size changes, so every screen picks up the new size at once.
                        .id("\(textSize.rawValue)-\(String(describing: systemTextSize))")
                }
                // Leaving the calendar brings the mail columns back.
                .onChange(of: calendar) { _, on in if !on && columns == .detailOnly { columns = .all } }
                .task {
                    await store.start()
                    if Demo.launchedForScreens { await showScreen() }
                }
            } else {
                WelcomeView()
            }
        }
        .composing($composing)
        .sheet(isPresented: $settings) { SettingsView().environmentObject(store) }
        .sheet(item: $store.labelPicking) { LabelPicker(target: $0).environmentObject(store) }
        .labelEditing()
        .onReceive(NotificationCenter.default.publisher(for: .lanternCompose)) { _ in composing = ComposeDraft.new(store: store) }
        // A new email from Siri, Shortcuts or a mail link, and a search from Shortcuts (MailIntents.swift).
        .onReceive(MailLinks.shared.$compose) { draft in
            guard let draft else { return }
            MailLinks.shared.compose = nil
            if store.hasAccounts { composing = draft }
        }
        .onReceive(MailLinks.shared.$search) { words in
            guard let words, !words.isEmpty else { return }
            MailLinks.shared.search = nil
            contacts = false; newsletters = false; calendar = false
            store.searchScope = .allMail
            store.search = words
            Task { await store.reloadList() }
        }
        .onOpenURL { url in
            // An email file (.eml) opened from Files or Finder: the mail server reads it (Email/parse, 1.9).
            if EmailFiles.isEmail(url) { EmailFiles.shared.openFile(url, store: store) }
            else { _ = MailLinks.shared.open(url, store: store) }
        }
        .modifier(EmailFileSheet())
        // Apple's rating prompt, a moment after a send, once JMAP Connect has been in use a while (RatingPrompt.swift).
        .modifier(RatingPromptHost())
        #if os(macOS)
        // Mail links open a new email in this window rather than a second main window.
        .handlesExternalEvents(preferring: ["mailto"], allowing: ["*"])
        #endif
        // An email found in Spotlight opens in the list (Spotlight.swift).
        .onContinueUserActivity(Spotlight.activity) { activity in
            guard let ref = Spotlight.ref(activity) else { return }
            contacts = false; newsletters = false; calendar = false
            Task { await store.show(ref) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lanternContacts)) { _ in if store.hasAccounts { showContacts() } }
        .onReceive(AlertRouter.shared.$pending) { ref in
            guard let ref else { return }
            AlertRouter.shared.pending = nil
            Task { await store.show(ref) }
        }
        .overlay(alignment: .bottom) {
            UndoSendBar(reopen: { d in composing = d })
        }
        .overlay(alignment: .bottom) {
            UndoMoveBar()
        }
        // Deleting for good (in the Bin) and Empty Bin ask here first (DeleteForGood.swift).
        .modifier(ForGoodQuestion())
        // A Focus changed which accounts show: redraw and reload the list.
        .onReceive(NotificationCenter.default.publisher(for: FocusAccounts.changed)) { _ in
            store.objectWillChange.send()
            Task { await store.reloadList() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AddContactRequest.note)) { note in
            guard let r = note.userInfo?["request"] as? AddContactRequest else { return }
            showContacts()
            Task { await people.add(r, store: store) }
        }
        .overlay(alignment: .bottom) {
            if let problem = store.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .toastAboveButtonBar { store.problem = nil }
                    .onTapGesture { store.problem = nil }
                    .task(id: problem) {
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        if store.problem == problem { store.problem = nil }
                    }
            }
        }
        #if os(iOS)
        // The app's Text size setting moves the device's own text size up or down, for every screen and sheet.
        .dynamicTypeSize(TextSize.effective(systemTextSize))
        #endif
    }
}

private struct Empty: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "envelope.open").font(Look.size(34, weight: .light)).foregroundStyle(.tertiary)
            Text("No conversation selected").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.paper)
    }
}

// MARK: Folders

struct Sidebar: View {
    @EnvironmentObject var store: Store
    let compose: () -> Void
    let settings: () -> Void
    var contacts: () -> Void = {}
    /// Whether Contacts is showing; picking any folder goes back to mail.
    var showingContacts: Binding<Bool>? = nil
    var newsletters: () -> Void = {}
    /// Whether the newsletter manager is showing; picking any folder goes back to mail.
    var showingNewsletters: Binding<Bool>? = nil
    var calendar: () -> Void = {}
    /// Whether the calendar is showing; picking any folder goes back to mail.
    var showingCalendar: Binding<Bool>? = nil
    @AppStorage(NewslettersModel.key) private var newsletterManager = true
    @ObservedObject private var layout = SidebarLayout.shared
    /// On iPhone, which screen is showing. The split view sets it to .sidebar when you go back to the folders;
    /// tapping a folder sets it to .content, even when that folder was already open.
    var column: Binding<NavigationSplitViewColumn>? = nil

    @State private var naming: Naming?
    @State private var inboxTargeted = false
    @State private var folderName = ""

    /// The highlighted folder. It's kept here rather than read straight from the store so the list can clear
    /// it: on iPhone, going back to the folders clears the highlight, and only then does tapping the same folder
    /// (Inbox, say, after closing Settings) open it again. Before, the list still thought Inbox was chosen and
    /// the tap did nothing.
    @State private var chosen: Folder? = .allInboxes

    private var picked: Binding<Folder?> {
        Binding(get: { chosen }, set: { f in
            chosen = f
            if let f {
                showingContacts?.wrappedValue = false
                showingNewsletters?.wrappedValue = false
                showingCalendar?.wrappedValue = false
                column?.wrappedValue = .content
                Task { await store.open(f) }
            }
        })
    }

    var body: some View {
        List(selection: picked) {
            Section {
                Label(store.accounts.count > 1 ? "All inboxes" : "Inbox", systemImage: "tray.2")
                    .badge(store.unreadInboxes)
                    .background(RoundedRectangle(cornerRadius: 6).fill(inboxTargeted ? Look.accent.opacity(0.22) : .clear).padding(-4))
                    // Dropped here, a conversation goes back to its own account's inbox.
                    .dropDestination(for: String.self) { ids, _ in
                        let result = ids
                        Task { await store.dropOnInboxes(result) }
                        return true
                    } isTargeted: { inboxTargeted = $0 }
                    .tag(Folder.allInboxes)
                // Contacts sits with the Inbox as a place to go, like Fastmail's own sidebar (Paul: an icon by
                // Settings looked like a profile button).
                if layout.shows("contacts"), store.accounts.contains(where: { $0.client.canContacts }) {
                    let on = showingContacts?.wrappedValue == true
                    Button(action: contacts) {
                        Label("Contacts", systemImage: "person.2")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // Highlighted like a chosen folder while Contacts is open.
                    .listRowBackground(on ? RoundedRectangle(cornerRadius: 6).fill(Look.accent.opacity(0.22)).padding(.horizontal, 10) : nil)
                }
                if layout.shows("calendar"), store.accounts.contains(where: CalendarModel.supports) {
                    let on = showingCalendar?.wrappedValue == true
                    Button(action: calendar) {
                        Label("Calendar", systemImage: "calendar")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(on ? RoundedRectangle(cornerRadius: 6).fill(Look.accent.opacity(0.22)).padding(.horizontal, 10) : nil)
                }
                if newsletterManager {
                    let on = showingNewsletters?.wrappedValue == true
                    Button(action: newsletters) {
                        Label("Newsletters", systemImage: "newspaper")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(on ? RoundedRectangle(cornerRadius: 6).fill(Look.accent.opacity(0.22)).padding(.horizontal, 10) : nil)
                }
            }
            SmartFolderRows(opened: {
                showingContacts?.wrappedValue = false
                showingNewsletters?.wrappedValue = false
                showingCalendar?.wrappedValue = false
                column?.wrappedValue = .content
                chosen = nil
            })
            LabelRows(opened: {
                showingContacts?.wrappedValue = false
                showingNewsletters?.wrappedValue = false
                showingCalendar?.wrappedValue = false
                column?.wrappedValue = .content
                chosen = nil
            })
            ForEach(store.shownAccounts) { s in
                Section {
                    ForEach(s.tree) { entry in
                        if !(store.accounts.count == 1 && entry.box.role == "inbox") && !store.isHidden(entry, in: s)
                            && !layout.isHidden(entry.box, account: s.id) && !entry.ancestors.contains(where: { a in layout.hiddenFolders.contains(s.id + "/" + a) }) {
                            FolderRow(entry: entry, state: s, naming: $naming)
                                .tag(Folder.mailbox(account: s.id, id: entry.box.id))
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        AccountDot(account: s.account, size: 7)
                        Text(s.account.label).lineLimit(1)
                    }
                    .contextMenu {
                        Button { naming = Naming(state: s, box: nil, renaming: false) } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    }
                }
            }
            // Get started: a short checklist for new people, under the folders (GetStarted.swift). Inside the list on
            // the Mac too, so it scrolls with the folders: pinned under the list it made the sidebar taller than the
            // window, which pushed the whole window up under the toolbar and stopped the lists scrolling (Paul, 17 Dec 2026).
            Section {
                GetStartedCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowBackground(Color.clear)
            }
        }
        .alert(naming?.title ?? "", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $folderName)
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming?.renaming == true ? "Rename" : "Create") {
                if let n = naming {
                    let name = folderName
                    Task {
                        if n.renaming, let box = n.box { await store.rename(box, to: name, in: n.state) }
                        else { await store.newFolder(name, in: n.state, inside: n.box) }
                    }
                }
                naming = nil
            }
        }
        .onChange(of: store.folder) { _, f in if chosen != f && column?.wrappedValue != .sidebar { chosen = f } }
        // Back on the folders (iPhone): clear the highlight so tapping the same folder opens it again.
        .onChange(of: column?.wrappedValue) { _, c in if c == .sidebar { chosen = nil } }
        // Contacts open: no folder is highlighted, so clicking any folder (Inbox too) goes back to mail.
        .onChange(of: showingContacts?.wrappedValue) { _, on in if on == true { chosen = nil } }
        .onChange(of: showingNewsletters?.wrappedValue) { _, on in if on == true { chosen = nil } }
        .onChange(of: showingCalendar?.wrappedValue) { _, on in if on == true { chosen = nil } }
        .onChange(of: naming?.id) { _, _ in folderName = naming?.renaming == true ? (naming?.box?.name ?? "") : "" }
        .listStyle(.sidebar)
        #if os(macOS)
        // The folder icons take the colour theme; on the Mac they would otherwise follow the system accent colour.
        .listItemTint(Look.accent)
        // A soft wash of the theme colour behind the folders, so the theme shows (Paul, 17 Dec 2026: "the colour
        // change is very small").
        .scrollContentBackground(.hidden)
        .background(Look.accent.opacity(0.10))
        #endif
        .modifier(SolidForScreenshots())
        .navigationTitle("Mail")
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button(action: compose) { Label("New message", systemImage: "square.and.pencil") }
                        .buttonStyle(.borderless)
                    Spacer()

                }
                .padding(.horizontal, 12).padding(.vertical, 9)
            }
            .background(.bar)
        }
        #else
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: settings) { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }

            ToolbarItem(placement: .topBarTrailing) {
                Button(action: compose) { Image(systemName: "square.and.pencil") }.accessibilityLabel("New message")
            }
        }
        #endif
    }
}

/// A folder being named: a new one (inside `box`, if set) or `box` itself being renamed.
struct Naming: Identifiable {
    let id = UUID()
    let state: AccountState
    let box: Mailbox?
    let renaming: Bool
    var title: String { renaming ? "Rename folder" : box.map { String(localized: "New folder in \($0.name)") } ?? "New folder" }
}

/// One folder in the sidebar: its unread count, an arrow to fold its subfolders away, a menu to add or rename
/// folders, and a place to drop conversations.
struct FolderRow: View {
    @Environment(\.layoutDirection) private var direction
    @EnvironmentObject var store: Store
    let entry: FolderEntry
    let state: AccountState
    @Binding var naming: Naming?
    @State private var targeted = false

    var body: some View {
        let box = entry.box
        HStack(spacing: 2) {
            if entry.hasChildren {
                Button { withAnimation(.snappy) { store.toggleCollapsed(box, in: state) } } label: {
                    // Forward points left in Arabic, Hebrew, Persian and Urdu, so it turns the other way to point down.
                    Image(systemName: "chevron.forward")
                        .font(Look.size(10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(store.isCollapsed(box, in: state) ? 0 : (direction == .rightToLeft ? -90 : 90)))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(store.isCollapsed(box, in: state) ? String(localized: "Show folders inside \(box.name)") : String(localized: "Hide folders inside \(box.name)"))
            } else {
                Color.clear.frame(width: 14, height: 14)
            }
            Label(box.name, systemImage: box.icon)
        }
        .padding(.leading, CGFloat(entry.depth) * 14)
        .badge(box.showsUnread ? (box.unreadEmails ?? 0) : 0)
        .background(RoundedRectangle(cornerRadius: 6).fill(targeted ? Look.accent.opacity(0.22) : .clear).padding(-4))
        .dropDestination(for: String.self) { ids, _ in
            let result = ids
            Task { _ = await store.drop(result, on: box, in: state) }
            return true
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button { naming = Naming(state: state, box: box, renaming: false) } label: { Label("New folder inside", systemImage: "folder.badge.plus") }
            if box.role == nil {
                Button { naming = Naming(state: state, box: box, renaming: true) } label: { Label("Rename", systemImage: "pencil") }
            }
            if SidebarLayout.shared.canMove(box, by: -1, in: state) {
                Button { SidebarLayout.shared.move(box, by: -1, in: state) } label: { Label("Move up", systemImage: "arrow.up") }
            }
            if SidebarLayout.shared.canMove(box, by: 1, in: state) {
                Button { SidebarLayout.shared.move(box, by: 1, in: state) } label: { Label("Move down", systemImage: "arrow.down") }
            }
            if store.canEmpty(box) {
                Button(role: .destructive) { store.askToEmpty(box, in: state) } label: { Label(String(localized: "Empty \(box.name)"), systemImage: "trash.slash") }
            }
            if box.role != "inbox" {
                Button { SidebarLayout.shared.setHidden(box, account: state.id, true) } label: { Label("Hide from sidebar", systemImage: "eye.slash") }
            }
            if entry.hasChildren {
                Button { store.toggleCollapsed(box, in: state) } label: {
                    store.isCollapsed(box, in: state)
                        ? Label("Show folders inside", systemImage: "chevron.down")
                        : Label("Hide folders inside", systemImage: "chevron.right")
                }
            }
        }
    }
}

// MARK: The list

struct MessageList: View {
    #if os(iOS)
    /// True on iPad and on the iPhone Duo's inner screen, false on other iPhones and the Duo's outer screen.
    @Environment(\.wideScreen) private var wideScreen
    #endif
    @EnvironmentObject var store: Store
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let compose: () -> Void
    #if os(macOS)
    @FocusState private var searchFocused: Bool
    #endif

    /// The search being shown, for each result's "why it matched" line (nil when not searching).
    private var query: SearchQuery? {
        let words = store.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : SearchQuery(words)
    }

    private func pick(_ s: SearchSuggestion) {
        store.search = s.search
        RecentSearches.add(s.search)
        Task { await store.reloadList() }
    }

    /// What tapping a row does. Normally it opens the email; while selecting it ticks or unticks it instead.
    /// This goes through the list's own selection: an extra tap gesture on the rows stopped taps from opening
    /// emails on iPhone in 1.2 (reported in the community, 6 Dec 2026).
    private var rowTap: Binding<Item.ID?> {
        Binding(
            get: { store.selecting ? nil : store.selection },
            set: { id in choose(id) }
        )
    }

    /// The last email ticked while selecting, and when: on the Mac a click can reach both the list and the row's own
    /// click handler below, and the second must not untick what the first just ticked.
    @State private var lastTick: (id: Item.ID, at: Date)?

    private func choose(_ id: Item.ID?) {
        if store.selecting {
            guard let id, let item = store.list.first(where: { $0.id == id }) else { return }
            if let last = lastTick, last.id == id, Date().timeIntervalSince(last.at) < 0.5 { return }
            lastTick = (id, Date())
            store.togglePicked(item)
        } else {
            store.selection = id
        }
    }

    /// Deletes the picked emails, or the one that's open. False when there's nothing to delete.
    @discardableResult
    private func deleteChosen() -> Bool {
        if store.selecting {
            guard !store.picked.isEmpty else { return false }
            Task { await store.bulkDelete() }
            return true
        }
        guard let id = store.selection, let item = store.list.first(where: { $0.id == id }) else { return false }
        Task { await store.delete(item) }
        return true
    }

    var body: some View {
        List(selection: rowTap) {
            ForEach(store.list) { item in
                HStack(spacing: 10) {
                    if store.selecting {
                        Image(systemName: store.picked.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(store.picked.contains(item.id) ? Look.accent : Color.secondary)
                            .accessibilityLabel(store.picked.contains(item.id) ? "Selected" : "Not selected")
                    }
                    Row(item: item, showAccount: store.accounts.count > 1 && (store.folder == .allInboxes || store.searchingAllMail),
                        place: store.searchingAllMail ? store.place(of: item) : nil, query: query,
                        thread: Conversations.grouped ? store.conversationInfo[Conversations.key(item)] : nil,
                        snippet: query == nil ? nil : store.snippets[item.id])
                }
                    .contentShape(Rectangle())
                    // Found by the tap test that runs before every TestFlight build (TapTest/TapTest.swift).
                    .accessibilityIdentifier("email-row")
                    .tag(item.id)
                    .onDrag { NSItemProvider(object: item.id as NSString) }
                    // A label dragged from the sidebar onto an email adds that label to it (Paul, 17 Dec 2026).
                    .dropDestination(for: String.self) { values, _ in
                        let keys = values.compactMap { $0.hasPrefix(MailLabels.dragPrefix) ? String($0.dropFirst(MailLabels.dragPrefix.count)) : nil }
                        guard !keys.isEmpty else { return false }
                        Task { for k in keys { await store.setMailLabel(item, k, on: true) } }
                        return true
                    }
                    #if os(macOS)
                    // On the Mac, dragging a row (to drop it on a folder) can stop a click from choosing it in the list,
                    // so the email never opened and the reading pane kept saying "No conversation selected" (Matt,
                    // community, 14 Dec 2026, Mac 1.3 on macOS 26.7). The row now opens on a click itself, and a double
                    // click opens it in its own window. Both run alongside the list's own handling, never instead of it.
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        openWindow(value: MessageRef(account: item.account.id, email: item.email.id))
                    })
                    .simultaneousGesture(TapGesture().onEnded { choose(item.id) })
                    #endif
                    #if os(iOS)
                    .contextMenu { actions(item) }
                    #endif
                    .swipeActions(edge: .leading) {
                        Button { Task { await store.setUnread(item, !item.email.isUnread) } } label: {
                            Label(item.email.isUnread ? "Read" : "Unread", systemImage: item.email.isUnread ? "envelope.open" : "envelope.badge")
                        }
                        .tint(Look.accent)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { Task { await store.delete(item) } } label: { Label("Delete", systemImage: "trash") }
                            .tint(Look.softRed) // the app's blue accent was taking over (Paul, 20 Nov 2026)
                        Button { Task { await store.archive(item) } } label: { Label("Archive", systemImage: "archivebox") }
                            .tint(.gray)
                    }
                    .onAppear { if item.id == store.list.last?.id { Task { await store.loadMore() } } }
            }
            if store.list.isEmpty && !store.listLoading {
                Text(store.search.isEmpty ? (store.listFilter == .all ? "Nothing here" : "No \(store.listFilter.title.lowercased()) emails here") : "No emails match")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 40)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        // The Delete key on its own deletes the open email, or the ticked ones while selecting, on the Mac and on an
        // iPad with a keyboard (Paul, 19 Dec 2026). Only while the list has the keyboard, so never while typing.
        // The Delete key deletes the chosen email (Paul, 20 Dec 2026). On the Mac the list keeps the key for itself,
        // so it comes through the Delete command; on an iPad keyboard it arrives as a key press.
        #if os(macOS)
        .onDeleteCommand { deleteChosen() }
        #endif
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in deleteChosen() ? .handled : .ignored }
        #if os(macOS)
        // Right click for actions; double click opens the email in a window of its own.
        .contextMenu(forSelectionType: Item.ID.self) { ids in
            if let item = ids.first.flatMap({ id in store.list.first { $0.id == id } }) { actions(item) }
        } primaryAction: { ids in
            if let item = ids.first.flatMap({ id in store.list.first { $0.id == id } }) {
                openWindow(value: MessageRef(account: item.account.id, email: item.email.id))
            }
        }
        #endif
        .overlay { if store.listLoading && store.list.isEmpty { ProgressView() } }
        .navigationTitle(store.listTitle)
        #if os(macOS)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search, or try from: to: subject: has:attachment", text: $store.search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit { RecentSearches.add(store.search); Task { await store.reloadList() } }
                    if !store.search.isEmpty {
                        PinSearchButton().buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
                        Button { store.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 9).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(Look.ground))
                .padding(.horizontal, 12).padding(.vertical, 8)
                // Suggestions while the search box is in use: people, an address, narrowing words, recent searches.
                if searchFocused { SearchSuggestionsList(pick: pick) }
                if !store.search.isEmpty {
                    Picker("Search in", selection: $store.searchScope) {
                        Text("All mail").tag(SearchScope.allMail)
                        Text(store.folderTitle).tag(SearchScope.thisFolder)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, 12).padding(.bottom, 8)
                }
                Divider()
            }
            .background(.bar)
        }
        #else
        .searchable(text: $store.search, prompt: "Search")
        .searchSuggestions {
            ForEach(store.searchSuggestions(for: store.search).prefix(8)) { s in
                Button { pick(s) } label: { Label(s.title, systemImage: s.icon) }
            }
        }
        .searchScopes($store.searchScope) {
            Text("All mail").tag(SearchScope.allMail)
            Text(store.folderTitle).tag(SearchScope.thisFolder)
        }
        .onSubmit(of: .search) { RecentSearches.add(store.search); Task { await store.reloadList() } }
        #endif
        .onChange(of: store.searchScope) { _, _ in
            if !store.search.trimmingCharacters(in: .whitespaces).isEmpty { Task { await store.reloadList() } }
        }
        .task { await store.prepareSearchSuggestions() }
        .onChange(of: store.search) { _, words in
            // Saved mail answers as you type; pressing Return asks the server too.
            Task { if words.isEmpty { await store.reloadList() } else { await store.searchSaved() } }
        }
        .safeAreaInset(edge: .top, spacing: 0) { PausedBar() }
        .safeAreaInset(edge: .top, spacing: 0) { EmptyFolderBar() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.selecting { SelectionBar() }
            else if store.offline || store.outbox > 0 { OfflineBar() }
        }
        .onChange(of: store.folder) { _, _ in store.endSelecting() }
        .refreshable { await store.refresh() }
        #if os(macOS)
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 520)
        .toolbar {
            ToolbarItem { CatchUpButton() }
            ToolbarItem { SelectButton() }
            ToolbarItem { ListFilterMenu() }
            ToolbarItem { PauseMenu() }
            ToolbarItem {
                Button { Task { await store.refresh() } } label: { Label("Check for new mail", systemImage: "arrow.clockwise") }
                    .help("Check for new mail")
            }
            ToolbarItem {
                Button(action: compose) { Label("New message", systemImage: "square.and.pencil") }
                    .help("New message (⌘N)")
            }
        }
        #else
        .toolbar {
            ToolbarItem(placement: .bottomBar) { ListFilterMenu() }
            ToolbarItem(placement: .topBarTrailing) { PinSearchButton() }
            ToolbarItem(placement: .topBarTrailing) { SelectButton() }
            ToolbarItem(placement: .topBarTrailing) { CatchUpButton() }
            ToolbarItem(placement: .bottomBar) { PauseMenu() }
            ToolbarItem(placement: .bottomBar) { Spacer() }
            // Wide screens (iPad, the iPhone Duo's inner screen): at the top of the list, as in Apple's Mail. Down in the
            // corner it sat over the emails and got lost (Paul, 9 Dec). Narrow screens (iPhone, the Duo's outer screen)
            // keep it at the bottom, within reach of a thumb. Screen size, not device, as the Duo is both.
            ToolbarItem(placement: wideScreen ? .topBarTrailing : .bottomBar) {
                Button(action: compose) { Label("New message", systemImage: "square.and.pencil") }
            }
        }
        #endif
    }

    @ViewBuilder private func actions(_ item: Item) -> some View {
        Button { Task { await store.setUnread(item, !item.email.isUnread) } } label: {
            Label(item.email.isUnread ? "Mark as read" : "Mark as unread", systemImage: "envelope.badge")
        }
        Button { Task { await store.flag(item) } } label: {
            Label(item.email.isFlagged ? "Remove star" : "Star", systemImage: item.email.isFlagged ? "star.slash" : "star")
        }
        Divider()
        Button { Task { await store.archive(item) } } label: { Label("Archive", systemImage: "archivebox") }
        SnoozeMenu(item: item, canPick: false)
        MoveMenu(item: item)
        if let again = store.moveAgainTarget(for: item) {
            Button { Task { await store.moveAgain(item) } } label: { Label("Move again to \(again.name)", systemImage: "folder.badge.plus") }
        }
        Button { store.labelPicking = .one(item) } label: { Label("Labels…", systemImage: "tag") }
        Button(role: .destructive) { Task { await store.delete(item) } } label: { Label("Delete", systemImage: "trash") }
        VIPButton(address: item.email.sender.email)
        if store.isWaiting(item) {
            Button { Task { await store.stopWaiting(item) } } label: { Label("Stop waiting for a reply", systemImage: "hourglass.bottomhalf.filled") }
        }
        if store.inSpam(item) {
            Button { Task { await store.markSpam(item, false) } } label: { Label("Not spam", systemImage: "tray.and.arrow.up") }
        } else {
            Button { Task { await store.markSpam(item, true) } } label: { Label("Mark as spam", systemImage: "xmark.bin") }
        }
        #if os(macOS)
        Divider()
        Button { openWindow(value: MessageRef(account: item.account.id, email: item.email.id)) } label: {
            Label("Open in new window", systemImage: "macwindow")
        }
        #endif
    }
}

/// One conversation in the list: who, when, what about, and the first words.
/// Says when the app is working from saved mail, and how many emails are waiting to send.
private struct OfflineBar: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let waiting = store.outbox == 1 ? "1 email waiting to send" : "\(store.outbox) emails waiting to send"
        HStack(spacing: 7) {
            Image(systemName: store.offline ? "wifi.slash" : "paperplane")
            Text(store.offline ? (store.outbox > 0 ? String(localized: "Offline. \(waiting)") : "Offline. Showing mail saved on this device")
                               : "Sending \(waiting.replacingOccurrences(of: " waiting to send", with: ""))")
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }
}

/// How the email list looks (Settings > Reading). Compact (a 1.2 reader, 6 Dec 2026) drops the picture and the
/// preview, so each email is its sender and subject.
enum ListStyle: String {
    case comfortable, compact
    static let key = "listStyle"
}

struct Row: View {
    let item: Item
    let showAccount: Bool
    var place: String? = nil
    /// While searching: what was searched for, so the row can show why it matched.
    var query: SearchQuery? = nil
    /// Who's in the conversation and how many emails it holds, once the store has counted them.
    var thread: Conversations.Info? = nil
    /// While searching: the server's highlighted subject and preview (SearchSnippet/get), when it gives them.
    var snippet: SearchSnippet? = nil
    @AppStorage(ListStyle.key) private var style = ListStyle.comfortable

    private var compact: Bool { style == .compact }
    /// With Gravatar pictures turned off the list leaves out the circles altogether, like Fastmail's own app
    /// (asked for in the community, 6 Dec 2026).
    @AppStorage(Gravatar.key) private var gravatar = true

    var body: some View {
        let e = item.email
        HStack(alignment: .top, spacing: 11) {
            if !compact && gravatar { Avatar(address: e.sender, size: 40) }
            VStack(alignment: .leading, spacing: compact ? 1 : 3) {
                HStack(spacing: 6) {
                    if e.isUnread { Circle().fill(Look.accent).frame(width: 7, height: 7).accessibilityLabel("Unread") }
                    // A conversation of two or more emails shows everyone in it ("Julien, me") and how many there are,
                    // so a reply can't hide behind the first sender's name (Paul, 19 Dec 2026).
                    if let thread, thread.count > 1, !thread.people.isEmpty {
                        Text(thread.people)
                            .font(Look.size(15, weight: e.isUnread ? .bold : .semibold))
                            .lineLimit(1)
                        Text("\(thread.count)")
                            .font(Look.size(12, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(.secondary.opacity(0.15)))
                            .accessibilityLabel(Text("\(thread.count) emails"))
                            .fixedSize()
                    } else {
                        Text(e.sender.display)
                            .font(Look.size(15, weight: e.isUnread ? .bold : .semibold))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if e.isFlagged { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Look.star).accessibilityLabel("Starred") }
                    if e.isMuted { Image(systemName: "bell.slash.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Muted") }
                    if e.hasAttachment == true { Image(systemName: "paperclip").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Attachment") }
                    Text(When.short(e.date))
                        .font(Look.size(13, weight: e.isUnread ? .semibold : .regular))
                        .foregroundStyle(e.isUnread ? Look.accent : .secondary)
                }
                HStack(spacing: 6) {
                    (snippet?.subject.map(Text.marked) ?? Text.highlighting(e.title, query?.highlights ?? []))
                        .font(Look.size(14, weight: e.isUnread ? .medium : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    LabelChips(email: e, small: true).layoutPriority(-1)
                }
                if !compact {
                    (snippet?.preview.map(Text.marked) ?? Text.highlighting(e.preview ?? "", query?.highlights ?? []))
                        .font(Look.size(13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let query {
                    let why = query.reasons(e)
                    if !why.isEmpty {
                        Label("Found in " + why.joined(separator: ", "), systemImage: "text.magnifyingglass")
                            .font(.caption2).foregroundStyle(Look.accent)
                            .lineLimit(1)
                    }
                }
                if showAccount || place != nil {
                    HStack(spacing: 5) {
                        if showAccount { AccountDot(account: item.account, size: 6); Text(item.account.label) }
                        if let place { Image(systemName: "folder"); Text(place) }
                    }
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
        }
        // A little more room between emails, like Apple Mail (Paul, 21 Nov 2026); less in the compact list.
        #if os(macOS)
        .padding(.vertical, compact ? 4 : 9)
        #else
        .padding(.vertical, compact ? 3 : 7)
        #endif
        .contentShape(Rectangle())
    }
}

/// Every folder of the item's account, to move a conversation into. Find a folder at the top opens a search box
/// that finds a folder by any word in its name (Chris W., 16 Dec 2026: typing "linkedin" in a menu jumped to the first
/// folder starting with L, not to "Pro: LinkedIn").
struct MoveMenu: View {
    @EnvironmentObject var store: Store
    let item: Item
    @State private var finding = false

    var body: some View {
        Menu {
            if let s = store.state(for: item.account) {
                Button { finding = true } label: { Label("Find a folder", systemImage: "magnifyingglass") }
                Divider()
                ForEach(s.tree) { entry in
                    Button(String(repeating: "  ", count: entry.depth) + entry.box.name) {
                        Task { await store.move(item, to: entry.box) }
                    }
                }
                // Other accounts on the same server that this sign in can reach (Email/copy, 1.9).
                let others = store.accounts.filter { store.copier(from: s, to: $0) != nil }
                if !others.isEmpty {
                    Divider()
                    ForEach(others) { other in
                        Menu {
                            ForEach(other.tree) { entry in
                                Menu(String(repeating: "  ", count: entry.depth) + entry.box.name) {
                                    Button { Task { await store.copyAcross(item, to: other, box: entry.box, move: true) } } label: {
                                        Label("Move here", systemImage: "folder")
                                    }
                                    Button { Task { await store.copyAcross(item, to: other, box: entry.box, move: false) } } label: {
                                        Label("Copy here", systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        } label: { Label(other.account.label, systemImage: "person.crop.circle") }
                    }
                }
            }
        } label: { Label("Move to", systemImage: "folder") }
        .sheet(isPresented: $finding) {
            if let s = store.state(for: item.account) {
                FolderFinder(state: s) { box in Task { await store.move(item, to: box) } }
            }
        }
    }
}

/// A search box over an account's folders: type any part of any word ("linkedin", "bank") and pick from the matches.
/// Return moves to the top match.
struct FolderFinder: View {
    @Environment(\.dismiss) private var dismiss
    let state: AccountState
    let pick: (Mailbox) -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    /// Letters and digits only, without accents or case, so "linkedin" finds "Pro: LinkedIn" and "cafe" finds "Café".
    static func plain(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            .map(String.init).joined()
    }

    /// The folder's full path, parents first, as shown under each match.
    private func path(_ e: FolderEntry) -> String {
        (e.ancestors.compactMap { state.box(id: $0)?.name } + [e.box.name]).joined(separator: " › ")
    }

    private var matches: [FolderEntry] {
        let words = Self.plain(typed).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return state.tree }
        let scored: [(FolderEntry, Int)] = state.tree.compactMap { e in
            let name = Self.plain(e.box.name)
            let full = Self.plain(path(e))
            guard words.allSatisfy({ full.contains($0) || full.replacingOccurrences(of: " ", with: "").contains($0) }) else { return nil }
            // Best first: the name starts with it, then a word in the name does, then anywhere in the path.
            let nameWords = name.split(separator: " ")
            let score = name.hasPrefix(words[0]) ? 0 : nameWords.contains { $0.hasPrefix(words[0]) } ? 1 : name.contains(words[0]) ? 2 : 3
            return (e, score)
        }
        return scored.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Folder name", text: $typed)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .onSubmit { if let first = matches.first { pick(first.box); dismiss() } }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
            .padding([.horizontal, .top], 12)
            List {
                ForEach(matches) { e in
                    Button {
                        pick(e.box); dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(e.box.name, systemImage: e.box.icon)
                            if e.depth > 0 {
                                Text(path(e)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .overlay {
                if matches.isEmpty { ContentUnavailableView.search(text: typed) }
            }
            }
            .navigationTitle("Move to")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                }
            }
            .onAppear { focused = true }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 440)
        #endif
    }
}

/// The Mac sidebar is see-through glass, which the screenshot picture can't draw, so it's solid in screenshot runs only.
private struct SolidForScreenshots: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        if Demo.launchedForScreens {
            content.scrollContentBackground(.hidden).background(Color(nsColor: .windowBackgroundColor))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// Whether the whole screen is wide (regular width), as on iPad and the iPhone Duo's inner screen. Set once on the
/// mail columns, because a column on its own reports a compact width even on a wide screen.
private struct WideScreenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var wideScreen: Bool {
        get { self[WideScreenKey.self] }
        set { self[WideScreenKey.self] = newValue }
    }
}
#endif
