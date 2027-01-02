// Writing a new email, a reply, a reply to all or a forward, from any of your addresses on any account.

import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import AudioToolbox
#endif

struct ComposeDraft: Identifiable {
    let id = UUID()
    var account: Account?
    var identityId: String?
    /// The exact address to send as, when the identity covers a whole domain (*@example.com).
    var fromEmail = ""
    /// The address the email being answered was sent to, when none of your sending addresses covers it yet.
    var unmatched: String?
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var text = ""
    var replyTo: Email?
    /// The saved draft this was opened from, so saving again or sending replaces it rather than leaving a copy.
    var draftId: String?
    /// Threading headers carried over from a saved draft that was a reply.
    var savedThreading: (inReplyTo: String?, references: [String])?
    /// Files already on a saved draft.
    var attachments: [Outgoing] = []
    /// For a scheduled email opened to edit: the time it was due to go, kept unless changed.
    var sendAt: Date?

    var threading: (inReplyTo: String?, references: [String]) { savedThreading ?? Store.threading(replyTo) }

    /// "-- " and the signature, the standard way, so other mail apps know where it starts.
    static func signed(_ signature: String) -> String {
        signature.isEmpty ? "" : "-- \n" + signature
    }

    @MainActor static func new(store: Store) -> ComposeDraft {
        var s = store.accounts.first
        if case .mailbox(let a, _) = store.folder { s = store.state(id: a) ?? s }
        let identity = s.flatMap { store.defaultIdentity($0) }
        let sig = identity.map { signed(store.signature(for: $0)) } ?? ""
        return ComposeDraft(account: s?.account, identityId: identity?.id, text: sig.isEmpty ? "" : "\n\n" + sig)
    }

    @MainActor static func reply(to e: Email, account: Account, all: Bool, quoting text: String, store: Store) -> ComposeDraft {
        let s = store.state(for: account)
        let mine = Set(((s?.identities ?? []).map(\.email) + [account.username]).map { $0.lowercased() })
        let wroteTo = (e.to ?? []) + (e.cc ?? [])
        let ids = s?.identities ?? []
        // Answer from the address it was sent to: an exact match first, then a whole-domain identity.
        var fromEmail = ""
        var identity = ids.first { id in !id.isWildcard && wroteTo.contains { id.covers($0.email) } }
        if identity == nil {
            for a in wroteTo {
                if let w = ids.first(where: { $0.isWildcard && $0.covers(a.email) }) { identity = w; fromEmail = a.email; break }
            }
        }
        // Sent to an address of yours (an alias, say) that isn't set up for sending yet: offer to add it.
        // Only your own domains count: shared ones like fastmail.com belong to everyone.
        let ownDomains = Set(ids.map(\.domain).filter { d in
            !(d.hasPrefix("fastmail.") || d.hasPrefix("messagingengine.") || ["sent.com", "gmail.com", "icloud.com", "outlook.com"].contains(d))
        })
        let unmatched = identity == nil
            ? wroteTo.first { a in ownDomains.contains(a.email.split(separator: "@").last.map { String($0).lowercased() } ?? "") }?.email
            : nil
        if identity == nil { identity = s.flatMap { store.defaultIdentity($0) } }
        let fromMe = mine.contains(e.sender.email.lowercased())
        let answer = fromMe ? (e.to ?? []) : (e.replyTo?.isEmpty == false ? e.replyTo! : [e.sender])
        var cc: [EmailAddress] = []
        if all {
            let taken = Set(answer.map { $0.email.lowercased() }).union(mine)
            var seen = Set<String>()
            cc = wroteTo.filter { a in
                let key = a.email.lowercased()
                return !taken.contains(key) && seen.insert(key).inserted
            }
        }
        let title = e.title
        return ComposeDraft(account: account, identityId: identity?.id, fromEmail: fromEmail, unmatched: unmatched,
                            to: answer.map(\.full).joined(separator: ", "),
                            cc: cc.map(\.full).joined(separator: ", "),
                            subject: title.lowercased().hasPrefix("re:") ? title : "Re: \(title)",
                            text: "\n\n" + block(identity, store) + quote(e, text),
                            replyTo: e)
    }

    @MainActor static func forward(_ e: Email, account: Account, quoting text: String, store: Store) -> ComposeDraft {
        let s = store.state(for: account)
        let title = e.title
        let header = [
            "---------- Forwarded message ----------",
            "From: \(e.sender.full)",
            "Date: \(When.long(e.date))",
            "Subject: \(title)",
            "To: \((e.to ?? []).map(\.full).joined(separator: ", "))"
        ].joined(separator: "\n")
        let identity = s.flatMap { store.defaultIdentity($0) }
        return ComposeDraft(account: account, identityId: identity?.id,
                            subject: title.lowercased().hasPrefix("fwd:") ? title : "Fwd: \(title)",
                            text: "\n\n" + block(identity, store) + header + "\n\n" + text)
    }

    /// Picks a saved draft up again, with its addresses, words and files.
    @MainActor static func editing(_ e: Email, account: Account, text: String, attachments: [Attachment], store: Store) -> ComposeDraft {
        let ids = store.state(for: account)?.identities ?? []
        let from = e.from?.first?.email ?? ""
        var fromEmail = ""
        var identity = ids.first { !$0.isWildcard && $0.email.lowercased() == from.lowercased() }
        if identity == nil, let w = ids.first(where: { $0.isWildcard && $0.covers(from) }) { identity = w; fromEmail = from }
        if identity == nil { identity = store.state(for: account).flatMap { store.defaultIdentity($0) } }
        return ComposeDraft(account: account, identityId: identity?.id, fromEmail: fromEmail,
                            to: (e.to ?? []).map(\.full).joined(separator: ", "),
                            cc: (e.cc ?? []).map(\.full).joined(separator: ", "),
                            bcc: (e.bcc ?? []).map(\.full).joined(separator: ", "),
                            subject: e.subject ?? "", text: text, draftId: e.id,
                            savedThreading: (e.inReplyTo?.first, e.references ?? []),
                            attachments: attachments.map { Outgoing(blobId: $0.blobId, name: $0.name, type: $0.type, size: $0.size) })
    }

    /// The signature followed by a blank line, or nothing if there isn't one.
    @MainActor private static func block(_ identity: Identity?, _ store: Store) -> String {
        guard let identity else { return "" }
        let sig = signed(store.signature(for: identity))
        return sig.isEmpty ? "" : sig + "\n\n"
    }

    /// "On Wed 18 Nov 2026 at 10:47, Maya Chen wrote:" and the email below it, each line marked with >.
    private static func quote(_ e: Email, _ text: String) -> String {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }
        return String(localized: "On \(When.long(e.date)), \(e.sender.display) wrote:\n") + lines.joined(separator: "\n")
    }
}

struct ComposeView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State var draft: ComposeDraft
    /// Cc, Bcc and From shown in full, rather than folded into one line under To.
    @State private var more = false
    @State private var sending = false
    @State private var problem: String?
    @FocusState private var focus: Field?
    @State private var files: [Outgoing] = []
    @State private var uploading = 0
    @State private var picking = false
    /// A large file going to your own storage, to be sent as a link (LargeFiles.swift), and how far it has got.
    @State private var linkName: String?
    @State private var linkProgress = 0.0
    /// Files already sent to your storage: shown as chips like attachments and only put into the email (as a
    /// file card above the signature) when it's sent or saved, so the body can't be broken by editing round them (Paul, 19 Dec).
    @State private var links: [String] = []
    /// A big file waiting for an OK to upload on mobile data.
    @State private var waitingFile: (url: URL, name: String, type: String, size: Int64)?
    /// What the email looked like when it opened, to tell whether closing it would lose anything.
    @State private var start = ""
    @State private var askingToClose = false
    @State private var savingDraft = false
    #if os(iOS)
    @State private var photos: [PhotosPickerItem] = []
    #endif

    private enum Field { case to, cc, bcc, from, subject, body }
    /// When to send, for Send later. Nil sends now.
    @State private var sendAt: Date?
    /// Remind me if nobody replies in this many days (follow up reminders). Nil for no reminder.
    @State private var remindDays: Int?
    /// Text from a template or snippet, waiting to go in at the cursor.
    @State private var insertText: String?
    @State private var savingTemplate = false
    @State private var pickingTime = false
    @State private var pickedTime = Date().addingTimeInterval(3600)

    /// True in a compose window of its own (Mac, or iPad after Open in new window), where the window has its own
    /// title bar and can be any size.
    let inWindow: Bool
    /// The email as it opened, to put a saved draft back as it was if the changes are thrown away.
    private let original: ComposeDraft
    /// Keeps the email in Drafts as it's written, so a slow email is never lost (DraftKeeper).
    @State private var keeper: DraftKeeper
    @State private var pause: Task<Void, Never>?
    /// Sent, thrown away or handed to another window: nothing more to keep.
    @State private var finished = false
    #if os(iOS)
    @Environment(\.supportsMultipleWindows) private var multipleWindows
    @Environment(\.openWindow) private var openWindow
    #endif

    init(draft: ComposeDraft, inWindow: Bool = false) {
        self.inWindow = inWindow
        original = draft
        // A saved draft (or one called back with Undo send) carries its link blocks in the text: take them out into chips.
        let split = LinkCard.split(draft.text)
        var shown = draft
        shown.text = split.text
        let whole = Self.withLinks(shown, split.blocks)
        _links = State(initialValue: split.blocks)
        _keeper = State(initialValue: DraftKeeper(draftId: draft.draftId, snapshot: Self.snapshot(whole, draft.attachments)))
        _draft = State(initialValue: shown)
        _more = State(initialValue: !draft.cc.isEmpty || !draft.bcc.isEmpty)
        _files = State(initialValue: draft.attachments)
        _sendAt = State(initialValue: draft.sendAt.flatMap { $0 > Date() ? $0 : nil })
        _start = State(initialValue: Self.snapshot(whole, draft.attachments))
    }

    /// The draft with its link blocks put back into the text, above the signature: what is saved and sent.
    private static func withLinks(_ d: ComposeDraft, _ links: [String]) -> ComposeDraft {
        guard !links.isEmpty else { return d }
        var out = d
        out.text = LinkCard.place(links.joined(separator: "\n\n"), in: d.text)
        return out
    }

    /// What's written now, link blocks included.
    private var full: ComposeDraft { Self.withLinks(draft, links) }

    private static func snapshot(_ d: ComposeDraft, _ files: [Outgoing]) -> String {
        [d.to, d.cc, d.bcc, d.subject, d.text, files.map(\.blobId).joined(separator: ",")].joined(separator: "\u{1}")
    }

    /// Something has been written or changed since the email opened.
    private var changed: Bool { Self.snapshot(full, files) != start }

    /// Closing asks first when there's something to lose: keep it in Drafts, throw it away, or carry on writing.
    private func close() {
        if changed { askingToClose = true } else { dismiss() }
    }

    private func saveAndClose() async {
        guard let account = draft.account, let s = store.state(for: account),
              let identity = s.identities.first(where: { $0.id == draft.identityId }) else { problem = "Choose who it's from first."; return }
        savingDraft = true; problem = nil
        pause?.cancel()
        await keeper.idle()
        do {
            let address = identity.isWildcard && !draft.fromEmail.isEmpty ? draft.fromEmail.trimmingCharacters(in: .whitespaces) : nil
            let id = try await store.saveDraft(account: account, identity: identity, as: address, to: EmailAddress.parse(draft.to),
                                      cc: EmailAddress.parse(draft.cc), bcc: EmailAddress.parse(draft.bcc), subject: draft.subject, text: full.text,
                                      threading: draft.threading, attachments: files, replacing: keeper.draftId)
            keeper.saved(id, Self.snapshot(full, files))
            finished = true
            dismiss()
        } catch {
            problem = String(localized: "Couldn't save the draft: \(error.localizedDescription)")
        }
        savingDraft = false
    }

    // MARK: Keeping it in Drafts as you write

    /// After a few seconds without typing, the email is saved to Drafts (replacing the copy before), so it's safe
    /// if the window closes, the app quits or the device restarts, and you can carry on from any device.
    private func typed() {
        pause?.cancel()
        guard !finished else { return }
        pause = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            keep()
        }
    }

    /// Saves what's written now, if it changed since it opened and since the last save.
    private func keep() {
        let now = Self.snapshot(full, files)
        guard !finished, !sending, uploading == 0, now != start, now != keeper.snapshot,
              let account = draft.account, let s = store.state(for: account),
              let identity = s.identities.first(where: { $0.id == draft.identityId }) else { return }
        let d = full, f = files, store = store
        let address = identity.isWildcard && !d.fromEmail.isEmpty ? d.fromEmail.trimmingCharacters(in: .whitespaces) : nil
        keeper.save(now) { replacing in
            try await store.saveDraft(account: account, identity: identity, as: address, to: EmailAddress.parse(d.to),
                                      cc: EmailAddress.parse(d.cc), bcc: EmailAddress.parse(d.bcc), subject: d.subject, text: d.text,
                                      threading: d.threading, attachments: f, replacing: replacing)
        }
    }

    /// The window or sheet went away without Send or a choice (the window's close button or ⌘W): keep the latest.
    private func leaving() {
        guard !finished else { return }
        pause?.cancel()
        keep()
        finished = true
    }

    /// Delete or Discard changes: removes the copy kept while writing, or puts a saved draft back as it was.
    private func throwAway() async {
        finished = true
        pause?.cancel()
        await keeper.idle()
        if keeper.madeCopy, let id = keeper.draftId, let account = draft.account {
            if original.draftId != nil, let s = store.state(for: account),
               let identity = s.identities.first(where: { $0.id == original.identityId }) {
                let o = original
                let address = identity.isWildcard && !o.fromEmail.isEmpty ? o.fromEmail : nil
                _ = try? await store.saveDraft(account: account, identity: identity, as: address, to: EmailAddress.parse(o.to),
                                               cc: EmailAddress.parse(o.cc), bcc: EmailAddress.parse(o.bcc), subject: o.subject, text: o.text,
                                               threading: o.threading, attachments: o.attachments, replacing: id)
            } else {
                await store.discardDraft(id, account: account)
            }
        }
        dismiss()
    }

    #if os(iOS)
    /// iPad: carries on writing in a window of its own, beside the mail.
    private func moveToWindow() async {
        pause?.cancel()
        finished = true
        // Any save still going finishes first, so the window carries on from the copy it made.
        await keeper.idle()
        var d = written
        d.draftId = keeper.draftId
        d.sendAt = sendAt
        // The new window starts from here, so it asks before closing only if it changes again.
        ComposeWindows.shared.hold(d)
        openWindow(value: d.id)
        dismiss()
    }

    private var canMoveToWindow: Bool {
        multipleWindows && UIDevice.current.userInterfaceIdiom == .pad && !inWindow
    }
    #endif

    @ViewBuilder private var closeChoices: some View {
        Button("Save to Drafts") { Task { await saveAndClose() } }
        Button(original.draftId == nil ? "Delete" : "Discard changes", role: .destructive) { Task { await throwAway() } }
        Button("Keep writing", role: .cancel) {}
    }

    /// Every address you can send from, across every account.
    private var choices: [(Account, Identity)] {
        store.accounts.flatMap { s in s.identities.map { (s.account, $0) } }
    }

    private var chosenKey: Binding<String> {
        Binding(
            get: { "\(draft.account?.id ?? "")|\(draft.identityId ?? "")" },
            set: { key in
                let parts = key.split(separator: "|").map(String.init)
                guard parts.count == 2 else { return }
                let old = identity(draft.account, draft.identityId).map { ComposeDraft.signed(store.signature(for: $0)) } ?? ""
                let before = draft.account
                draft.account = store.accounts.first { $0.id == parts[0] }?.account
                // Files belong to the account they were uploaded to; bring them along (Blob/copy when it can, 1.9).
                if let before, let after = draft.account, before.id != after.id, !files.isEmpty {
                    let moving = files
                    uploading += 1
                    Task {
                        files = await store.carry(moving, from: before, to: after)
                        uploading -= 1
                    }
                }
                draft.identityId = parts[1]
                let new = identity(draft.account, draft.identityId).map { ComposeDraft.signed(store.signature(for: $0)) } ?? ""
                if !old.isEmpty, draft.text.contains(old) {
                    draft.text = draft.text.replacingOccurrences(of: old, with: new)
                } else if old.isEmpty, !new.isEmpty, draft.replyTo == nil, draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    draft.text = "\n\n" + new
                }
            })
    }

    private func identity(_ account: Account?, _ id: String?) -> Identity? {
        guard let account, let s = store.state(for: account) else { return nil }
        return s.identities.first { $0.id == id }
    }

    private var chosen: Identity? { identity(draft.account, draft.identityId) }

    /// A whole-domain identity needs the exact address typed in, at that domain.
    private var fromOK: Bool {
        guard let id = chosen, id.isWildcard else { return true }
        let a = draft.fromEmail.trimmingCharacters(in: .whitespaces)
        return a.contains("@") && id.covers(a) && !a.contains(" ")
    }

    private var canSend: Bool {
        !(EmailAddress.parse(draft.to) + EmailAddress.parse(draft.bcc)).isEmpty && draft.account != nil && draft.identityId != nil && fromOK && !sending && uploading == 0
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            if !inWindow {
                HStack {
                    Text(title).font(Look.size(15, weight: .semibold))
                    Spacer()
                    Button { close() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
                }
                .padding(.horizontal, 20).frame(height: 48)
                Divider()
            }
            form
            Divider()
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).lineLimit(2) }
                Button { picking = true } label: { Label("Attach", systemImage: "paperclip") }
                    .buttonStyle(.borderless)
                    .help("Attach files (⇧⌘A)")
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                templatesMenu
                Spacer()
                // A proper Send button with its word (Paul, 2 Jan 2027: the icon alone in a small red box looked unfinished).
                // The shortcut moves to the tooltip and the menu instead of faint text beside it.
                sendButton.buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(.horizontal, 20).frame(height: 54)
        }
        .frame(minWidth: inWindow ? 520 : 680, idealWidth: 680, maxWidth: inWindow ? .infinity : 680,
               minHeight: inWindow ? 400 : 580, idealHeight: 580, maxHeight: inWindow ? .infinity : 580)
        .background(Look.paper)
        .navigationTitle(windowTitle)
        .sheet(isPresented: $savingTemplate) { saveTemplateSheet }
        .onAppear { focus = draft.to.isEmpty ? .to : .body }
        .task { for s in store.accounts { await s.loadContacts() } }
        .confirmationDialog("Save this email to Drafts?", isPresented: $askingToClose, titleVisibility: .visible) { closeChoices }
            message: { Text("You can pick it up again from your Drafts folder.") }
        .interactiveDismissDisabled(changed)
        .disabled(savingDraft)
        .focusedSceneValue(\.composing, true)
        .onChange(of: Self.snapshot(draft, files)) { _, _ in typed() }
        .onDisappear { leaving() }
        #else
        NavigationStack {
            VStack(spacing: 0) {
                form
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).padding()
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
                ToolbarItem(placement: .confirmationAction) { sendButton }
                // While typing the bottom bar is under the keyboard, so Templates also sits just above it (Paul, 11 Dec).
                ToolbarItemGroup(placement: .keyboard) {
                    templatesMenu
                    Spacer()
                    Button { focus = nil } label: { Label("Hide keyboard", systemImage: "keyboard.chevron.compact.down") }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    PhotosPicker(selection: $photos, matching: .any(of: [.images, .videos])) {
                        Label("Photos", systemImage: "photo")
                    }
                    Button { picking = true } label: { Label("Files", systemImage: "paperclip") }
                    templatesMenu
                    Spacer()
                    if canMoveToWindow {
                        Button { Task { await moveToWindow() } } label: { Label("Open in new window", systemImage: "macwindow.badge.plus") }
                    }
                }
            }
            .sheet(isPresented: $savingTemplate) { saveTemplateSheet }
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                Task { for item in items { await addPhoto(item) } }
            }
        }
        .onAppear { focus = draft.to.isEmpty ? .to : .body }
        .task { for s in store.accounts { await s.loadContacts() } }
        .confirmationDialog("Save this email to Drafts?", isPresented: $askingToClose, titleVisibility: .visible) { closeChoices }
            message: { Text("You can pick it up again from your Drafts folder.") }
        .interactiveDismissDisabled(changed)
        .disabled(savingDraft)
        .focusedSceneValue(\.composing, true)
        .onChange(of: Self.snapshot(draft, files)) { _, _ in typed() }
        .onDisappear { leaving() }
        #endif
    }

    /// The window's title: the subject once there is one.
    private var windowTitle: String {
        let s = draft.subject.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? title : s
    }

    private var title: String {
        if draft.replyTo != nil { return "Reply" }
        if draft.subject.hasPrefix("Fwd:") { return "Forward" }
        return "New message"
    }

    private var sendButton: some View {
        HStack(spacing: 8) {
            RemindMenu(days: $remindDays)
            if canSendLater { laterMenu }
            Button { Task { await send() } } label: {
                if sending { ProgressView().controlSize(.small) }
                // Spelt out, not just an icon: Paul picked "In an hour" and couldn't tell which clock sends it.
                else if sendAt != nil { Label("Schedule", systemImage: "clock.badge.checkmark").labelStyle(.titleAndIcon).bold() }
                else { Label("Send", systemImage: "paperplane.fill").labelStyle(.titleAndIcon).bold().padding(.horizontal, 6) }
            }
            .help(sendAt != nil ? "Schedule (⌘↩)" : "Send (⌘↩)")
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canSend)
        }
        .sheet(isPresented: $pickingTime) { timePicker }
    }

    // MARK: Templates

    private var templatesMenu: some View {
        TemplatesMenu(account: draft.account, use: { t in
            if !t.isSnippet && draft.subject.trimmingCharacters(in: .whitespaces).isEmpty { draft.subject = t.subject }
            insertText = t.text
        }, saveCurrent: { savingTemplate = true })
    }

    /// Save as template: one sheet for the whole window, whichever Templates button asked for it.
    private var saveTemplateSheet: some View {
        SaveTemplateSheet(account: draft.account, text: Self.withoutSignature(draft.text), name: draft.subject)
            .environmentObject(store)
    }

    /// The body without the signature ("-- " and what follows), for saving as a template.
    static func withoutSignature(_ text: String) -> String {
        let cut = text.range(of: "\n-- \n").map { String(text[..<$0.lowerBound]) } ?? text
        return cut.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Send later

    /// Fastmail holds the email and sends it at the time chosen. Shown only when the server says it can.
    private var canSendLater: Bool {
        guard let account = draft.account, let s = store.state(for: account) else { return false }
        return s.client.maxDelayedSend > 0
    }

    private var laterLimit: Date {
        guard let account = draft.account, let s = store.state(for: account) else { return Date() }
        return Date().addingTimeInterval(TimeInterval(s.client.maxDelayedSend))
    }

    private var laterMenu: some View {
        Menu {
            ForEach(Self.laterChoices(), id: \.1) { name, date in
                if date <= laterLimit {
                    Button { sendAt = date } label: { Label(name, systemImage: "clock") }
                }
            }
            Button { pickedTime = sendAt ?? Date().addingTimeInterval(3600); pickingTime = true } label: {
                Label("Choose a time", systemImage: "calendar")
            }
            if sendAt != nil {
                Button { sendAt = nil } label: { Label("Send now instead", systemImage: "paperplane") }
            }
        } label: {
            Label("Send later", systemImage: "clock")
        }
        .help("Send later")
        #if os(macOS)
        .menuStyle(.borderlessButton).fixedSize()
        #endif
    }

    /// Later today, this evening, tomorrow morning and Monday morning, whichever are still ahead.
    static func laterChoices(now: Date = Date()) -> [(String, Date)] {
        let cal = Calendar.current
        func at(_ day: Date, _ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day }
        var out: [(String, Date)] = []
        let inHour = now.addingTimeInterval(3600)
        out.append(("In an hour", inHour))
        let evening = at(now, 18)
        if evening > inHour { out.append(("This evening at 6pm", evening)) }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
        out.append(("Tomorrow at 8am", at(tomorrow, 8)))
        if let monday = cal.nextDate(after: now, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime),
           !cal.isDate(monday, inSameDayAs: tomorrow) {
            out.append(("Monday at 8am", at(monday, 8)))
        }
        return out
    }

    private var timePicker: some View {
        NavigationStack {
            Form {
                DatePicker("Send at", selection: $pickedTime, in: Date().addingTimeInterval(120)...laterLimit)
                    #if os(iOS)
                    .datePickerStyle(.graphical)
                    #endif
                Text("Your mail server keeps the email and sends it then, even if this device is off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .navigationTitle("Send later")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { sendAt = pickedTime; pickingTime = false } label: { Label("Set time", systemImage: "checkmark") }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { pickingTime = false } label: { Label("Cancel", systemImage: "xmark") }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 300)
        #endif
    }

    // MARK: Contacts

    private func text(_ field: Field) -> Binding<String> {
        switch field {
        case .cc: return $draft.cc
        case .bcc: return $draft.bcc
        default: return $draft.to
        }
    }

    /// People matching what's being typed after the last comma, from Fastmail contacts and the inbox.
    private func matches(_ field: Field) -> [Contact] {
        let typed = text(field).wrappedValue.split(separator: ",", omittingEmptySubsequences: false).last
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        guard typed.count >= 2, !typed.contains("<") else { return [] }
        let already = Set(EmailAddress.parse(draft.to + "," + draft.cc + "," + draft.bcc).map { $0.email.lowercased() })
        let all = store.accounts.flatMap(\.contacts)
        var seen = Set<String>()
        return all.filter { c in
            !already.contains(c.id) && seen.insert(c.id).inserted
                && (c.email.lowercased().hasPrefix(typed) || c.name.lowercased().split(separator: " ").contains { $0.hasPrefix(typed) }
                    || c.name.lowercased().hasPrefix(typed))
        }
        .prefix(5).map { $0 }
    }

    @ViewBuilder private func suggestions(_ field: Field) -> some View {
        let found = matches(field)
        if !found.isEmpty {
            VStack(spacing: 0) {
                ForEach(found) { c in
                    Button { pick(c, field) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "person.crop.circle").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                if !c.name.isEmpty { Text(c.name).font(Look.size(14)) }
                                Text(c.email).font(Look.size(12.5)).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                        .padding(.horizontal, 20).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                Divider().padding(.leading, 20)
            }
            .background(Look.ground.opacity(0.5))
        }
    }

    private func pick(_ c: Contact, _ field: Field) {
        var parts = text(field).wrappedValue.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if !parts.isEmpty { parts.removeLast() }
        parts.append(c.line)
        text(field).wrappedValue = parts.filter { !$0.isEmpty }.joined(separator: ", ") + ", "
    }

    private func pickFirst(_ field: Field) {
        if let first = matches(field).first { pick(first, field) }
    }

    /// The address this will be sent from, for the folded line under To.
    private var fromAddress: String {
        if !draft.fromEmail.isEmpty { return draft.fromEmail }
        return chosen?.email ?? ""
    }

    private var form: some View {
        VStack(spacing: 0) {
            if let address = draft.unmatched, let account = draft.account {
                HStack(spacing: 10) {
                    Image(systemName: "at").foregroundStyle(.secondary)
                    Text("Sent to \(address), which isn't set up for sending.").font(Look.size(12.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task {
                            do {
                                if let made = try await store.addIdentity(address, account: account) {
                                    chosenKey.wrappedValue = "\(account.id)|\(made.id)"
                                }
                                draft.unmatched = nil
                            } catch {
                                problem = String(localized: "Couldn't add \(address): \(error.localizedDescription)")
                            }
                        }
                    } label: { Label("Reply from it", systemImage: "plus.circle") }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 20).frame(minHeight: 38)
                Divider().padding(.leading, 20)
            }
            row("To") {
                TextField("", text: $draft.to)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .to)
                    .onSubmit { pickFirst(.to) }
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
            if focus == .to { suggestions(.to) }
            // Like Apple Mail: Cc, Bcc and From fold into one quiet line under To until you tap it.
            if !more {
                Button { withAnimation(.snappy) { more = true } } label: {
                    HStack(spacing: 6) {
                        Text("Cc/Bcc, From:").foregroundStyle(.secondary)
                        Text(fromAddress).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .font(Look.size(14))
                    .padding(.horizontal, 20).frame(minHeight: 42)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Cc, Bcc and From: \(fromAddress)")
                Divider().padding(.leading, 20)
            }
            if more {
                row("Cc") {
                    TextField("", text: $draft.cc)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .cc)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
            }
            if more && focus == .cc { suggestions(.cc) }
            if more {
                row("Bcc") {
                    TextField("", text: $draft.bcc)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .bcc)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
            }
            if more && focus == .bcc { suggestions(.bcc) }
            if more && (choices.count > 1 || chosen?.isWildcard == true) {
                row("From") {
                    Picker("From", selection: chosenKey) {
                        ForEach(choices.indices, id: \.self) { i in
                            let (account, identity) = choices[i]
                            Text(store.accounts.count > 1 ? "\(identity.label), \(account.label)" : identity.label)
                                .tag("\(account.id)|\(identity.id)")
                        }
                    }
                    .labelsHidden()
                    Spacer()
                }
            }
            if more, let id = chosen, id.isWildcard {
                row("As") {
                    TextField("you@\(id.domain)", text: $draft.fromEmail)
                        .textFieldStyle(.plain)
                        .focused($focus, equals: .from)
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                    if !draft.fromEmail.isEmpty && !fromOK {
                        Text("Must end @\(id.domain)").font(Look.size(12)).foregroundStyle(.red)
                    }
                }
            }
            if let sendAt {
                HStack(spacing: 10) {
                    Image(systemName: "clock").foregroundStyle(Look.accent)
                    Text("Sends \(When.long(sendAt))").font(Look.size(13))
                    Spacer()
                    Button { self.sendAt = nil } label: { Label("Send now instead", systemImage: "xmark.circle") }
                        .buttonStyle(.borderless).font(Look.size(13))
                }
                .padding(.horizontal, 20).frame(minHeight: 38)
                Divider().padding(.leading, 20)
            }
            row("Subject") { TextField("", text: $draft.subject).textFieldStyle(.plain).focused($focus, equals: .subject) }
            if !files.isEmpty || !links.isEmpty || uploading > 0 { attachments }
            BodyEditor(text: $draft.text, focused: focus == .body, insert: $insertText, account: draft.account?.id)
                .font(Look.size(15)).lineSpacing(3)
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .body)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { for url in urls { await addFile(url) } } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { for url in urls { await addFile(url) } }
            return true
        }
        .confirmationDialog(waitingFile.map { String(localized: "Upload \(ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file)) on mobile data?") } ?? "",
                            isPresented: Binding(get: { waitingFile != nil }, set: { if !$0 { waitingFile = nil } }),
                            titleVisibility: .visible) {
            Button {
                if let w = waitingFile { waitingFile = nil; Task { await sendAsLink(w.url, name: w.name, type: w.type, size: w.size, mobileOK: true) } }
            } label: { Label("Upload", systemImage: "icloud.and.arrow.up") }
            Button("Cancel", role: .cancel) { waitingFile = nil }
        } message: {
            Text("\(waitingFile?.name ?? "") goes to your storage as a link.")
        }
    }

    /// The files added so far, each with a button to take it off again.
    private var attachments: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(files) { f in
                    HStack(spacing: 6) {
                        Image(systemName: "paperclip")
                        Text(f.name).lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(f.size), countStyle: .file)).foregroundStyle(.secondary)
                        Button { files.removeAll { $0.id == f.id } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(f.name)")
                    }
                    .font(Look.size(12.5))
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Look.ground))
                }
                ForEach(links, id: \.self) { block in
                    let title = LinkCard.title(of: block)
                    HStack(spacing: 6) {
                        Image(systemName: "link.icloud")
                        Text(title.name).lineLimit(1)
                        if !title.size.isEmpty { Text(title.size).foregroundStyle(.secondary) }
                        Button { links.removeAll { $0 == block }; typed() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(title.name)")
                    }
                    .font(Look.size(12.5))
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Look.ground))
                }
                if let linkName {
                    HStack(spacing: 6) {
                        Image(systemName: "link.icloud")
                        Text("Uploading \(linkName)").lineLimit(1)
                        ProgressView(value: linkProgress).frame(width: 80)
                    }
                    .font(Look.size(12.5)).foregroundStyle(.secondary)
                } else if uploading > 0 {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Adding…") }
                        .font(Look.size(12.5)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
        }
    }

    private func addFile(_ url: URL) async {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        // Big files go to your own storage and the email gets a link (Settings, Sending, Large files).
        if LargeFiles.shouldLink(size) {
            await sendAsLink(url, name: url.lastPathComponent, type: type, size: size)
            return
        }
        guard let data = try? Data(contentsOf: url) else { problem = String(localized: "Couldn't read \(url.lastPathComponent)."); return }
        await upload(data, name: url.lastPathComponent, type: type)
    }

    /// Uploads a file to your storage; its link goes in the email as a file card when it is sent.
    private func sendAsLink(_ url: URL, name: String, type: String, size: Int64, mobileOK: Bool = false) async {
        #if os(iOS)
        // Over 50 MB on mobile data asks first. The file is copied, as access to it ends when this returns.
        if !mobileOK, size > 50_000_000, LargeFiles.onMobileData {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
                let file = copy.appendingPathComponent(name)
                try FileManager.default.copyItem(at: url, to: file)
                waitingFile = (file, name, type, size)
            } catch { problem = String(localized: "Couldn't read \(name).") }
            return
        }
        #endif
        uploading += 1
        linkName = name
        linkProgress = 0
        defer { uploading -= 1; linkName = nil }
        do {
            let lines = try await LargeFiles.upload(url, name: name, type: type, size: size) { done in
                Task { @MainActor in linkProgress = done }
            }
            links.append(lines)
            typed()
        } catch {
            problem = String(localized: "Couldn't send \(name) as a link: \(error.localizedDescription)")
        }
    }

    #if os(iOS)
    private func addPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { problem = "Couldn't read that photo."; return }
        let kind = item.supportedContentTypes.first ?? .jpeg
        let ext = kind.preferredFilenameExtension ?? "jpg"
        let name = "Photo \(files.count + 1).\(ext)"
        let type = kind.preferredMIMEType ?? "image/jpeg"
        if LargeFiles.shouldLink(Int64(data.count)) {
            // Videos are often big: they go as a link from a copy on this device.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file = folder.appendingPathComponent(name)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file)
                await sendAsLink(file, name: name, type: type, size: Int64(data.count))
            } catch { problem = "Couldn't read that photo." }
            return
        }
        await upload(data, name: name, type: type)
    }
    #endif

    private func upload(_ data: Data, name: String, type: String) async {
        guard let account = draft.account else { return }
        uploading += 1
        defer { uploading -= 1 }
        do { files.append(try await store.attach(data, name: name, type: type, account: account)) }
        catch { problem = error.localizedDescription }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Wider with larger text sizes and never split over two lines ("Subjec t"), whatever the language.
                Text(label).font(Look.size(14)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .frame(minWidth: (58 * Look.textFactor).rounded(), alignment: .leading)
                content()
            }
            .padding(.horizontal, 20).frame(minHeight: 42)
            Divider().padding(.leading, 20)
        }
    }

    /// What's written now, to open again if the email is called back with Undo send.
    private var written: ComposeDraft {
        var d = full
        d.attachments = files
        d.sendAt = nil
        return d
    }

    private func send() async {
        guard let account = draft.account, let s = store.state(for: account),
              let identity = s.identities.first(where: { $0.id == draft.identityId }) else { return }
        sending = true; problem = nil
        // Let any save to Drafts finish first, so the copy it made is the one replaced.
        pause?.cancel()
        await keeper.idle()
        do {
            let address = identity.isWildcard ? draft.fromEmail.trimmingCharacters(in: .whitespaces) : nil
            try await store.send(account: account, identity: identity, as: address, to: EmailAddress.parse(draft.to),
                                 cc: EmailAddress.parse(draft.cc), bcc: EmailAddress.parse(draft.bcc), subject: draft.subject, text: full.text,
                                 threading: draft.threading, attachments: files, replacing: keeper.draftId, sendAt: sendAt,
                                 undoDraft: written)
            finished = true
            if let days = remindDays {
                FollowUps.track(account: account, subject: draft.subject, to: EmailAddress.parse(draft.to), days: days, sendAt: sendAt)
            }
            if sendAt == nil { SentSound.play() }
            // A calm moment to maybe ask for an App Store rating (RatingPrompt.swift).
            RatingPrompt.shared.noteSent(sample: account.kind == Demo.kind)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
        sending = false
    }
}

/// The message body. When you first move into it (Tab from Subject, or a tap), the cursor goes to the top,
/// on the blank line above the signature, rather than after "Paul" at the end. (Paul, 19 Nov.)
struct BodyEditor: View {
    @Binding var text: String
    let focused: Bool
    /// Text from a template or snippet to put in at the cursor (cleared once it's in).
    var insert: Binding<String?> = .constant(nil)
    /// The account being written from, for finding snippets.
    var account: String? = nil

    var body: some View {
        if #available(iOS 18, macOS 15, *) {
            TopCursorEditor(text: $text, focused: focused, insert: insert, account: account)
        } else {
            TextEditor(text: $text)
                .onChange(of: insert.wrappedValue) { _, new in
                    guard let new else { return }
                    insert.wrappedValue = nil
                    // No cursor to go by here: above the signature, or at the end.
                    if let sig = text.range(of: "\n-- \n") { text.insert(contentsOf: new + "\n", at: sig.lowerBound) }
                    else { text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + new }
                }
        }
    }
}

@available(iOS 18, macOS 15, *)
private struct TopCursorEditor: View {
    @Binding var text: String
    let focused: Bool
    @Binding var insert: String?
    let account: String?
    @State private var selection: TextSelection?
    @State private var placed = false

    @State private var linking = false
    @State private var linkAddress = "https://"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            formatBar
            TextEditor(text: $text, selection: $selection)
                .onAppear { place(focused) }
                .onChange(of: focused) { _, f in place(f) }
                .onChange(of: text) { old, new in expandSnippet(old, new) }
                .onChange(of: insert) { _, new in
                    guard let new else { return }
                    insert = nil
                    put(new)
                }
        }
        .alert("Add a link", isPresented: $linking) {
            TextField("https://", text: $linkAddress)
                #if os(iOS)
                .keyboardType(.URL).textInputAutocapitalization(.never)
                #endif
            Button("Cancel", role: .cancel) {}
            Button("Add") { link(linkAddress) }
        } message: { Text("The selected words link to this address.") }
    }

    /// Bold, italic, underline, lists and a link (Paul, 20 Nov 2026). They wrap the selected words in simple marks,
    /// and the email goes out formatted (Formatting.swift).
    private var formatBar: some View {
        HStack(spacing: 2) {
            tool("Bold", "bold", key: "b") { wrap("**") }
            tool("Italic", "italic", key: "i") { wrap("*") }
            tool("Underline", "underline", key: "u") { wrap("__") }
            Divider().frame(height: 16).padding(.horizontal, 4)
            tool("Bulleted list", "list.bullet", key: nil) { lines { _ in "- " } }
            tool("Numbered list", "list.number", key: nil) { lines { "\($0 + 1). " } }
            tool("Link", "link", key: "k") { linkAddress = "https://"; linking = true }
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func tool(_ name: String, _ icon: String, key: Character?, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Label(name, systemImage: icon).labelStyle(.iconOnly).frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(key.map { "\(name) (⌘\(String($0).uppercased()))" } ?? name)
        return Group {
            if let key { button.keyboardShortcut(KeyEquivalent(key), modifiers: .command) } else { button }
        }
    }

    /// The selected range, or the cursor as an empty range.
    private var picked: Range<String.Index> {
        if case .selection(let r) = selection?.indices, r.lowerBound >= text.startIndex, r.upperBound <= text.endIndex { return r }
        return text.endIndex..<text.endIndex
    }

    /// Puts a mark either side of the selection; with nothing selected, the cursor lands between the marks.
    private func wrap(_ mark: String) {
        let r = picked
        let inner = String(text[r])
        let start = text.distance(from: text.startIndex, to: r.lowerBound)
        text.replaceSubrange(r, with: mark + inner + mark)
        let from = text.index(text.startIndex, offsetBy: start + mark.count)
        let to = text.index(from, offsetBy: inner.count)
        selection = TextSelection(range: from..<to)
    }

    /// Starts each selected line (or the current line) with a bullet or number.
    private func lines(_ prefix: (Int) -> String) {
        let r = picked
        let lineStart = text[..<r.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let lineEnd = text[r.upperBound...].firstIndex(of: "\n") ?? text.endIndex
        let chunk = text[lineStart..<lineEnd].components(separatedBy: "\n")
        let done = chunk.enumerated().map { prefix($0.offset) + $0.element }.joined(separator: "\n")
        let start = text.distance(from: text.startIndex, to: lineStart)
        text.replaceSubrange(lineStart..<lineEnd, with: done)
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: start + done.count))
    }

    private func link(_ address: String) {
        let url = address.trimmingCharacters(in: .whitespaces)
        guard url.count > 8 || url.hasPrefix("mailto:") else { return }
        let r = picked
        let words = r.isEmpty ? url : String(text[r])
        let start = text.distance(from: text.startIndex, to: r.lowerBound)
        let made = "[\(words)](\(url))"
        text.replaceSubrange(r, with: made)
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: start + made.count))
    }

    /// Puts text in at the cursor (or over the selection), leaving the cursor after it.
    private func put(_ new: String) {
        let r = picked
        let start = text.distance(from: text.startIndex, to: r.lowerBound)
        text.replaceSubrange(r, with: new)
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: start + new.count))
    }

    /// ;name and a space just typed: swap it for the snippet. Works out where the one new character went by
    /// comparing before and after, so it doesn't depend on the cursor having caught up yet.
    private func expandSnippet(_ old: String, _ new: String) {
        guard new.count == old.count + 1, new == text else { return }
        let at = zip(old, new).prefix { $0 == $1 }.count + 1
        let cursor = new.index(new.startIndex, offsetBy: at)
        guard let (range, t) = Templates.shared.expansion(in: new, at: cursor, account: account) else { return }
        let start = new.distance(from: new.startIndex, to: range.lowerBound)
        var changed = new
        changed.replaceSubrange(range, with: t.text)
        text = changed
        // After the snippet and the space that set it off.
        selection = TextSelection(insertionPoint: text.index(text.startIndex, offsetBy: min(text.count, start + t.text.count + 1)))
    }

    private func place(_ f: Bool) {
        guard f, !placed else { return }
        placed = true
        selection = TextSelection(insertionPoint: text.startIndex)
    }
}

/// Keeps the email being written in Drafts, one save at a time, each replacing the copy before it.
@MainActor
final class DraftKeeper {
    /// The copy in Drafts now (the draft it was opened from, until the first save).
    private(set) var draftId: String?
    /// What was written at the last save.
    private(set) var snapshot: String
    /// True once a save here has made a new copy (so Delete has something to remove).
    private(set) var madeCopy = false
    private var last: Task<Void, Never>?

    init(draftId: String?, snapshot: String) {
        self.draftId = draftId
        self.snapshot = snapshot
    }

    /// Runs a save after any before it. `work` gets the copy to replace and returns the new copy's id.
    func save(_ now: String, _ work: @escaping (String?) async throws -> String) {
        let before = last
        last = Task { @MainActor in
            await before?.value
            if let id = try? await work(self.draftId), !id.isEmpty { self.saved(id, now) }
        }
    }

    /// Notes a save made elsewhere (Save to Drafts).
    func saved(_ id: String, _ now: String) {
        guard !id.isEmpty else { return }
        draftId = id
        snapshot = now
        madeCopy = true
    }

    /// Waits for any save still going.
    func idle() async { await last?.value }
}

/// The whoosh as an email goes, as in Apple's Mail (iPhone and iPad). A system sound, so the silent switch mutes it.
/// iOS doesn't let other apps read Settings > Sounds & Haptics > Sent Mail, so the app has its own switch
/// (Settings > Sending > Sound when sending), on unless turned off.
enum SentSound {
    static let key = "sentSound"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func play() {
        #if os(iOS)
        guard on else { return }
        AudioServicesPlaySystemSound(1001)   // Mail's own "sent" sound
        #endif
    }
}
