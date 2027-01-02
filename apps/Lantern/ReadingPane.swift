// The open conversation: the subject, earlier emails folded into one line each, and the chosen email in full
// with its attachments. The actions sit in the toolbar: reply, reply all, forward, archive, delete, move, star.

import SwiftUI
import QuickLook
import UniformTypeIdentifiers

struct ReadingPane: View {
    @EnvironmentObject var store: Store
    #if os(macOS)
    @ObservedObject private var toolbar = ReadingToolbar.shared
    #endif
    @AppStorage("remoteImages") private var remoteImages = true
    @AppStorage(Trackers.key) private var blockTrackers = true
    @AppStorage(PrivateAI.key) private var aiOn = false
    @AppStorage(DarkEmails.key) private var darkEmails = true
    @Environment(\.colorScheme) private var scheme
    /// Show as sent: this email on white, as designed, even in dark mode (back to dark on the next email).
    @State private var asSent = false
    private var dark: Bool { scheme == .dark && darkEmails && !asSent }
    /// The email with its trackers taken out, worked out once each time the email or the setting changes.
    @State private var cleaned: (html: String, blocked: Int)?
    private var blocked: Int { cleaned?.blocked ?? 0 }
    private var shownHTML: String { cleaned?.html ?? page?.html ?? "" }
    let item: Item
    let compose: (ComposeDraft) -> Void

    @State private var thread: [Email] = []
    @State private var open: String?
    @State private var page: (html: String, attachments: [Attachment])?
    /// A one time code in the email, for the Copy code button.
    @State private var signInCode: String?
    /// The email's words and, when it's in a language you don't read, which one (for Translate).
    @State private var plainText = ""
    @State private var foreignLanguage: Locale.Language?
    @State private var translating = false
    @State private var loading = true
    @State private var showImagesOnce = false
    @State private var preview: URL?
    @State private var saving: EmailFile?
    /// The email whose headers are showing (Show headers).
    @State private var headersOf: Email?
    @State private var pickingLabels = false
    /// Dates, addresses and numbers found in the email (shown above it on the Mac).
    @State private var found: [FoundItem] = []
    @State private var failed = false
    @State private var unsub: Unsubscribe?
    @State private var askingUnsub = false
    @State private var unsubDone: String?
    @State private var waiting: Waiting?
    @State private var cancelled = false
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// On iPhone and iPad the subject, sender and info rows fold away as you scroll down the email, leaving one line
    /// with the subject, and come back as you scroll up or tap that line, as in Apple's Mail.
    @State private var headerFolded = false
    @State private var lastScroll: CGFloat = 0
    @State private var scrollRun: CGFloat = 0
    private var narrow: Bool { sizeClass == .compact }
    #else
    private let headerFolded = false
    private let narrow = false
    #endif

    private var shown: Email { thread.first { $0.id == open } ?? thread.last ?? item.email }
    private var earlier: [Email] { thread.filter { $0.id != shown.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
          if headerFolded {
            foldedHeader
          } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(item.email.title)
                    .accessibilityIdentifier("open-email-title")
                    .font(Look.size(21, weight: .semibold))
                    .textSelection(.enabled)
                    .lineLimit(3)
                Spacer(minLength: 8)
                Button { Task { await store.flag(item) } } label: {
                    Image(systemName: item.email.isFlagged ? "star.fill" : "star")
                        .font(Look.size(17))
                        .foregroundStyle(item.email.isFlagged ? Look.star : .secondary)
                }
                .buttonStyle(.borderless)
                .help(item.email.isFlagged ? "Remove star" : "Star")
                .accessibilityLabel(item.email.isFlagged ? "Remove star" : "Star")
            }
            .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, MailLabels.on(item.email).isEmpty ? 10 : 4)

            if !MailLabels.on(item.email).isEmpty {
                Button { pickingLabels = true } label: { LabelChips(email: item.email) }
                    .buttonStyle(.plain)
                    .help("Change labels (⇧⌘T)")
                    .padding(.horizontal, 22).padding(.bottom, 10)
            }

            if !earlier.isEmpty {
                // The rest of the conversation as a stack of cards, oldest first: who, sent or received, star and
                // time (Paul, 21 Dec 2026, after Proton's conversation view). Click one to read it.
                let mine = Set(store.state(for: item.account)?.identities.map { $0.email.lowercased() } ?? [])
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(earlier) { e in
                            Button { choose(e) } label: { Folded(email: e, sent: mine.contains(e.sender.email.lowercased())) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 4)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: earlier.count < 5)
            }

            Header(email: shown, account: item.account)
                .padding(.horizontal, 22).padding(.vertical, 12)

            if let files = page?.attachments, !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(files) { a in
                            Button {
                                // A forwarded email opens as an email, not as a file (Email/parse, 1.9).
                                if EmailFiles.isEmail(a) { EmailFiles.shared.open = EmailFileRequest(account: item.account, source: .blob(a.blobId)) }
                                else { Task { preview = await store.file(a, account: item.account) } }
                            } label: {
                                Label { (Text("\(a.name)  ") + Text(a.sizeText).foregroundColor(.secondary)).lineLimit(1) }
                                    icon: { Image(systemName: a.icon) }
                                    .font(Look.size(12.5))
                                    .padding(.horizontal, 10).frame(height: 30)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Look.ground))
                            }
                            .buttonStyle(.plain)
                            .help("Open \(a.name)")
                        }
                    }
                    .padding(.horizontal, 22)
                }
                .padding(.bottom, 10)
            }

            if let files = page?.attachments, InvitationCard.file(in: files) != nil {
                InvitationCard(files: files, account: item.account)
            }

            if cancelled {
                Label("Not sent. It's back in Drafts.", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            } else if let waiting {
                HStack(spacing: 10) {
                    Image(systemName: "clock")
                    Text(waiting.sendAt.map { String(localized: "Sends \($0.formatted(date: .abbreviated, time: .shortened))") } ?? "Waiting to send")
                        .font(.callout)
                    Spacer()
                    Button { editScheduled(waiting) } label: { Label("Edit", systemImage: "pencil") }
                        .buttonStyle(.borderless)
                    Button {
                        Task { if await store.cancelScheduled(shown, waiting: waiting, account: item.account) { cancelled = true } }
                    } label: { Label("Don't send", systemImage: "xmark.circle") }
                        .buttonStyle(.borderless)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.bottom, 8)
            }

            if let unsubDone {
                HStack(spacing: 10) {
                    Label(unsubDone, systemImage: "checkmark.circle")
                    Spacer(minLength: 0)
                    // Senders can take days to stop: archive what's here and anything more that comes.
                    KeepOutButton(address: shown.sender.email).buttonStyle(.borderless)
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.bottom, 8)
            } else if narrow {
                // iPhone: the buttons say it all, so they share one row without the words beside them.
                if unsub != nil || picturesHidden {
                    HStack(spacing: 8) {
                        if unsub != nil {
                            Button { askingUnsub = true } label: { Label("Unsubscribe", systemImage: "hand.raised") }
                        }
                        if picturesHidden {
                            Button { showImagesOnce = true } label: { Label("Show pictures", systemImage: "photo") }
                        }
                        Spacer(minLength: 0)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .font(.callout).lineLimit(1)
                    .padding(.horizontal, 22).padding(.bottom, 8)
                    .confirmationDialog("Unsubscribe from \(shown.sender.display)?", isPresented: $askingUnsub, titleVisibility: .visible) {
                        if let unsub { Button { Task { await leave(unsub) } } label: { Label("Unsubscribe", systemImage: "hand.raised") } }
                        Button("Cancel", role: .cancel) {}
                    } message: { unsubMessage }
                }
            } else if let unsub {
                HStack(spacing: 10) {
                    Image(systemName: "envelope.badge")
                    Text("From a mailing list.").font(.callout)
                    Spacer()
                    Button { askingUnsub = true } label: { Label("Unsubscribe", systemImage: "hand.raised") }
                        .buttonStyle(.borderless)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.bottom, 8)
                .confirmationDialog("Unsubscribe from \(shown.sender.display)?", isPresented: $askingUnsub, titleVisibility: .visible) {
                    Button { Task { await leave(unsub) } } label: { Label("Unsubscribe", systemImage: "hand.raised") }
                    Button("Cancel", role: .cancel) {}
                } message: { unsubMessage }
            }

            if let language = foreignLanguage, EmailLanguage.available {
                TranslateBar(text: plainText, language: language)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }

            if let code = signInCode {
                SignInCodeBar(code: code)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }

            if aiOn && PrivateAI.available {
                AIEmailTools(email: shown, account: item.account, thread: thread, compose: compose)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }

            if blockTrackers && blocked > 0 {
                TrackersBlocked(count: blocked)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }

            if picturesHidden && (narrow ? unsubDone != nil : true) {
                HStack(spacing: 10) {
                    Image(systemName: "eye.slash")
                    Text("Pictures from the web are hidden.").font(.callout)
                    Spacer()
                    Button { showImagesOnce = true } label: { Label("Show pictures", systemImage: "photo") }
                        .buttonStyle(.borderless)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.bottom, 8)
            }

            #if os(macOS)
            if !found.isEmpty {
                FoundInEmail(items: found, subject: shown.title)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }
            #endif
          }
            Divider()
            Group {
                if let page {
                    // A white margin around every email, like Apple Mail, even when the email's own styles
                    // take its edges away.
                    EmailWebView(html: cleaned?.html ?? page.html, remoteImages: remoteImages || showImagesOnce, dark: dark,
                                 onScroll: { scrolled($0) })
                        #if os(macOS)
                        .padding(.horizontal, 24).padding(.top, 10)
                        #else
                        .padding(.horizontal, 10).padding(.top, 4)
                        // The email runs on under the bottom buttons to the edge of the screen, as the list
                        // and Apple Mail do, instead of stopping above them (Dan on iPhone Duo, 2 Jan 2027).
                        // The web view keeps its last lines clear of the buttons by itself, so nothing is hidden.
                        .ignoresSafeArea(.container, edges: .bottom)
                        #endif
                } else if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            Text(shown.preview ?? "").font(Look.size(15)).textSelection(.enabled)
                            if failed {
                                Text("Couldn't load the whole email.").font(Look.size(13)).foregroundStyle(.secondary)
                                Button { Task { await load() } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(dark ? Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255) : Color.white)
        }
        #if os(macOS)
        .onChange(of: page?.html, initial: true) { _, html in
            found = FoundItem.find(in: String((html.map(EmailText.plain) ?? "").prefix(20_000)), sent: shown.date)
        }
        #endif
        .onChange(of: page?.html, initial: true) { _, html in cleaned = html.map(Trackers.clean) }
        .onChange(of: page?.html, initial: true) { _, html in
            plainText = html.map(EmailText.plain) ?? shown.preview ?? ""
            signInCode = SignInCode.find(subject: shown.subject ?? "", text: plainText)
            foreignLanguage = EmailLanguage.foreign(plainText)
        }
        .onChange(of: blockTrackers) { _, _ in cleaned = page.map { Trackers.clean($0.html) } }
        .background(Look.paper)
        .quickLookPreview($preview)
        .fileExporter(isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } }),
                      document: saving, contentType: .emailMessage, defaultFilename: EmailFile.name(for: shown)) { _ in saving = nil }
        .sheet(item: $headersOf) { e in HeadersSheet(email: e, account: item.account).environmentObject(store) }
        .sheet(isPresented: $pickingLabels) { LabelPicker(target: .one(item)).environmentObject(store) }
        // A customisable toolbar (.toolbar(id:)) was tried for Chris W. in builds 373 and 383; with it, clicking an email
        // closed the Mac app (Paul, 17 Dec 2026), so the toolbar is fixed again until it can be tested on a Mac.
        .toolbar { tools }
        #if os(macOS)
        .touchBar { touchBarButtons }
        #endif
        .focusedSceneValue(\.messageActions, actions)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            // Faster flicking (Paul, 19 Dec 2026): show the conversation we already know (if any) and start on the
            // email straight away, while the fresh conversation comes in alongside rather than first.
            if let known = store.knownConversation(item) { thread = known }
            open = thread.last?.id
            async let fresh = store.conversation(item)
            await load()
            let all = await fresh
            let was = shown.id, last = open
            thread = all
            if open == last { open = all.last?.id }
            if shown.id != was { await load() }
            await store.markRead(thread, account: item.account)
            store.warmNeighbours(of: item)
        }
    }

    private var picturesHidden: Bool {
        !remoteImages && !showImagesOnce && page != nil && shownHTML.contains("http")
    }

    private var unsubMessage: Text {
        guard let unsub else { return Text("") }
        return Text(unsub.oneClick != nil ? "We'll tell the sender to stop, straight away."
                    : unsub.web != nil ? "The sender's unsubscribe page opens in your browser."
                    : "An email asking to unsubscribe opens, ready to send.")
    }

    /// The one line left when the header has folded away. Tap it to bring the header back.
    @ViewBuilder private var foldedHeader: some View {
        #if os(iOS)
        Button { withAnimation(.easeOut(duration: 0.2)) { headerFolded = false } } label: {
            HStack(spacing: 8) {
                Text(item.email.title).font(Look.size(15, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.down").font(Look.size(12, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.email.title)
        .accessibilityHint("Shows who sent it, and when")
        #endif
    }

    /// Folds the header after a steady scroll down the email and brings it back after a scroll up or at the top.
    /// Small wobbles are ignored so it doesn't flicker.
    private func scrolled(_ y: CGFloat) {
        #if os(iOS)
        let step = y - lastScroll
        lastScroll = y
        scrollRun = (step >= 0) == (scrollRun >= 0) ? scrollRun + step : step
        if !headerFolded && y > 60 && scrollRun > 40 {
            withAnimation(.easeOut(duration: 0.2)) { headerFolded = true }
        } else if headerFolded && (y <= 0 || scrollRun < -60) {
            withAnimation(.easeOut(duration: 0.2)) { headerFolded = false }
        }
        #endif
    }

    private func choose(_ e: Email) {
        #if os(iOS)
        headerFolded = false
        lastScroll = 0
        scrollRun = 0
        #endif
        open = e.id
        Task { await load() }
    }

    private func leave(_ u: Unsubscribe) async {
        if let url = u.oneClick {
            do {
                try await JMAPClient.oneClickUnsubscribe(url)
                unsubDone = "Unsubscribed. It can take the sender a few days to stop."
                return
            } catch {
                // The one click address didn't answer: fall back to the page or an email.
            }
        }
        if let url = u.web {
            openURL(url)
            unsubDone = "The unsubscribe page opened in your browser."
        } else if let address = u.mail {
            var d = ComposeDraft.new(store: store)
            d.to = address
            d.subject = "Unsubscribe"
            d.text = "Unsubscribe" + d.text
            compose(d)
        }
    }

    private func load() async {
        loading = true
        page = nil
        failed = false
        showImagesOnce = false
        asSent = false
        unsub = nil
        unsubDone = nil
        waiting = nil
        cancelled = false
        let e = shown, account = item.account
        Task { @MainActor in
            let w = await store.waiting(e, account: account)
            if open == e.id || (open == nil && e.id == shown.id) { waiting = w }
        }
        Task { @MainActor in
            let u = await store.unsubscribe(e, account: account)
            if open == e.id || (open == nil && e.id == shown.id) { unsub = u }
        }
        // The saved copy shows at once; the fresh one replaces it when it arrives.
        if let quick = await store.quickPage(e, account: account) {
            page = quick
            loading = false
        }
        // Fetched outside this view's task, so a list refresh that redraws the view can't cancel it halfway
        // and leave only the preview line showing. Tried twice before giving up.
        if let fresh = await Task(operation: { @MainActor () -> (html: String, attachments: [Attachment])? in
            for attempt in 0..<2 {
                if let p = await store.page(e, account: account) { return p }
                if attempt == 0 { try? await Task.sleep(nanoseconds: 600_000_000) }
            }
            return nil
        }).value, open == e.id || (open == nil && e.id == shown.id) {
            if fresh.html != page?.html || fresh.attachments.map(\.blobId) != page?.attachments.map(\.blobId) { page = fresh }
        }
        if page == nil, open == e.id || (open == nil && e.id == shown.id) {
            // Still nothing: show the whole plain text rather than just the preview line.
            let text = await store.text(e, account: account)
            if !text.isEmpty, text != e.preview { page = (EmailWebView.plain(text), []) } else { failed = true }
        }
        loading = false
    }

    // MARK: Actions

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        #if os(macOS)
        ToolbarItemGroup {
            Group {
            if store.isEditableDraft(item, shown) {
                Button { editDraft() } label: { Label("Edit draft", systemImage: "pencil") }
                    .help("Carry on writing this draft (⌘E)")
            }
            // In the order you set in Settings, Appearance, Toolbar (Chris W., #33).
            ForEach(toolbar.shown, id: \.self) { id in toolButton(id) }
            more
            }
            // The buttons take the theme colour, so the theme shows on the Mac (Paul, 17 Dec 2026).
            .foregroundStyle(Look.accent)
        }
        #else
        ToolbarItemGroup(placement: .bottomBar) {
            Button { Task { await store.archive(item) } } label: { Label("Archive", systemImage: "archivebox") }
            Spacer()
            SnoozeMenu(item: item)
            Spacer()
            Button { Task { await store.delete(item) } } label: { Label("Delete", systemImage: "trash") }
            Spacer()
            MoveMenu(item: item)
            Spacer()
            Menu { replyButtons } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        ToolbarItem(placement: .topBarTrailing) { more }
        #endif
    }

    #if os(macOS)
    /// One button of the reading toolbar, by its id in ReadingToolbar.
    @ViewBuilder private func toolButton(_ id: String) -> some View {
        switch id {
        case "reply":
            Button { reply(all: false) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }.help("Reply (⌘R)")
        case "replyAll":
            Button { reply(all: true) } label: { Label("Reply all", systemImage: "arrowshape.turn.up.left.2") }.help("Reply all (⇧⌘R)")
        case "forward":
            Button { forward() } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }.help("Forward (⇧⌘F)")
        case "archive":
            Button { Task { await store.archive(item) } } label: { Label("Archive", systemImage: "archivebox") }.help("Archive (⌃⌘A)")
        case "snooze":
            SnoozeMenu(item: item).help("Snooze: back in your inbox later")
        case "delete":
            Button { Task { await store.delete(item) } } label: { Label("Delete", systemImage: "trash") }.help("Delete (⌘⌫)")
        case "move":
            MoveMenu(item: item).help("Move to a folder")
        case "labels":
            Button { pickingLabels = true } label: { Label("Labels", systemImage: "tag") }.help("Add or take off labels (⇧⌘T)")
        case "spam":
            spamButton
        default:
            EmptyView()
        }
    }
    #endif

    #if os(macOS)
    /// The Touch Bar on MacBook Pros that have one: the everyday actions for the open email.
    @ViewBuilder private var touchBarButtons: some View {
        Button { reply(all: false) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        Button { reply(all: true) } label: { Label("Reply all", systemImage: "arrowshape.turn.up.left.2") }
        Button { forward() } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
        Button { Task { await store.archive(item) } } label: { Label("Archive", systemImage: "archivebox") }
        Button { Task { await store.delete(item) } } label: { Label("Delete", systemImage: "trash") }
        Button { Task { await store.flag(item) } } label: {
            Label(item.email.isFlagged ? "Unstar" : "Star", systemImage: item.email.isFlagged ? "star.slash" : "star")
        }
        Button { Task { await store.markSpam(item, !store.inSpam(item)) } } label: {
            Label(store.inSpam(item) ? "Not spam" : "Spam", systemImage: store.inSpam(item) ? "tray.and.arrow.up" : "xmark.bin")
        }
    }
    #endif

    private var spamButton: some View {
        let spam = store.inSpam(item)
        return Button { Task { await store.markSpam(item, !spam) } } label: {
            Label(spam ? "Not spam" : "Mark as spam", systemImage: spam ? "tray.and.arrow.up" : "xmark.bin")
        }
        .help(spam ? "Not spam: move back to the Inbox (⇧⌘J)" : "Mark as spam (⇧⌘J)")
        #if os(iOS)
        .keyboardShortcut("j", modifiers: [.command, .shift])
        #endif
    }

    @ViewBuilder private var replyButtons: some View {
        if store.isEditableDraft(item, shown) {
            Button { editDraft() } label: { Label("Edit draft", systemImage: "pencil") }
                .help("Carry on writing this draft (⌘E)")
        }
        Button { reply(all: false) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            .help("Reply (⌘R)")
        Button { reply(all: true) } label: { Label("Reply all", systemImage: "arrowshape.turn.up.left.2") }
            .help("Reply all (⇧⌘R)")
        Button { forward() } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
            .help("Forward (⇧⌘F)")
        #if os(iOS)
        Button { forwardAttached() } label: { Label("Forward as attachment", systemImage: "paperclip") }
        #endif
    }

    /// Everything the Mac's Message menu can do to this email.
    private var actions: MessageActions {
        MessageActions(reply: { reply(all: false) }, replyAll: { reply(all: true) }, forward: { forward() },
                       archive: { Task { await store.archive(item) } }, delete: { Task { await store.delete(item) } },
                       spam: { Task { await store.markSpam(item, !store.inSpam(item)) } },
                       toggleUnread: { Task { await store.setUnread(item, !item.email.isUnread) } },
                       toggleStar: { Task { await store.flag(item) } },
                       editDraft: store.isEditableDraft(item, shown) ? { editDraft() } : nil,
                       inSpam: store.inSpam(item), unread: item.email.isUnread, starred: item.email.isFlagged,
                       mute: { Task { await store.mute(item, !item.email.isMuted) } }, muted: item.email.isMuted,
                       print: { printEmail() }, forwardAttached: { forwardAttached() },
                       moveAgain: store.moveAgainTarget(for: item) == nil ? nil : { Task { await store.moveAgain(item) } },
                       moveAgainName: store.moveAgainTarget(for: item)?.name,
                       addSender: canAddSender ? { addSender() } : nil,
                       showHeaders: { headersOf = shown },
                       labels: { pickingLabels = true })
    }

    /// Paul: scheduled emails sit in Scheduled "so you can edit them". Stops the send, then opens it to change,
    /// with the same send time already set. Sending or scheduling it again replaces the copy in Drafts.
    private func editScheduled(_ w: Waiting) {
        let e = shown
        Task {
            let text = await store.text(e, account: item.account)
            let files = page?.attachments ?? []
            guard await store.cancelScheduled(e, waiting: w, account: item.account) else { return }
            cancelled = true
            var d = ComposeDraft.editing(e, account: item.account, text: text, attachments: files, store: store)
            d.sendAt = w.sendAt
            compose(d)
        }
    }

    /// Opens a saved draft for writing again; saving or sending it replaces the old copy.
    private func editDraft() {
        let e = shown
        Task {
            let text = await store.text(e, account: item.account)
            let files = page?.attachments ?? []
            compose(ComposeDraft.editing(e, account: item.account, text: text, attachments: files, store: store))
        }
    }

    private var more: some View {
        Menu {
            Button { Task { await store.flag(item) } } label: {
                Label(item.email.isFlagged ? "Remove star" : "Star", systemImage: item.email.isFlagged ? "star.slash" : "star")
            }
            Button { Task { await store.setUnread(item, true) } } label: { Label("Mark as unread", systemImage: "envelope.badge") }
            if let again = store.moveAgainTarget(for: item) {
                Button { Task { await store.moveAgain(item) } } label: { Label("Move again to \(again.name)", systemImage: "folder.badge.plus") }
                    .help("Move again (⌥⌘T)")
            }
            #if os(macOS)
            Button { forwardAttached() } label: { Label("Forward as attachment", systemImage: "paperclip") }
            #endif
            if canAddSender {
                Button { addSender() } label: { Label("Add sender to Contacts", systemImage: "person.crop.circle.badge.plus") }
            }
            VIPButton(address: shown.sender.email)
            if store.isWaiting(item) {
                Button { Task { await store.stopWaiting(item) } } label: { Label("Stop waiting for a reply", systemImage: "hourglass.bottomhalf.filled") }
            }
            Button { Task { await store.mute(item, !item.email.isMuted) } } label: {
                Label(item.email.isMuted ? "Unmute conversation" : "Mute conversation",
                      systemImage: item.email.isMuted ? "bell" : "bell.slash")
            }
            .help(item.email.isMuted ? "Let replies to this conversation into the inbox again" : "Replies to this conversation skip the inbox (⇧⌘M)")
            // Labels kept as keywords (Bulwark's way), plus Fastmail's own folder labels when turned on in Settings.
            #if os(iOS)
            Button { pickingLabels = true } label: { Label("Labels…", systemImage: "tag") }
            #endif
            #if os(iOS)
            spamButton
            #endif
            Divider()
            ShareLink(item: EmailText.forSharing(shown, html: page?.html), subject: Text(shown.title)) {
                Label("Share…", systemImage: "square.and.arrow.up")
            }
            if EmailLanguage.available && !plainText.isEmpty {
                Button { translating = true } label: { Label("Translate", systemImage: "character.bubble") }
            }
            Button { printEmail() } label: { Label("Print…", systemImage: "printer") }
            Button { save() } label: { Label("Save as…", systemImage: "square.and.arrow.down") }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button { headersOf = shown } label: { Label("Show headers", systemImage: "list.bullet.rectangle") }
                .help("See every header, the SPF, DKIM and DMARC results and the full source (⌥⌘U)")
            if scheme == .dark && darkEmails {
                Button { asSent.toggle() } label: {
                    Label(asSent ? "Show in dark" : "Show as sent", systemImage: asSent ? "moon.fill" : "sun.max")
                }
                .help("See this email on white, the way its sender designed it")
            }
        } label: { Label("More", systemImage: "ellipsis.circle") }
        .modifier(TranslateSheet(text: plainText, showing: $translating))
    }

    private func printEmail() {
        EmailPrinter.print(shown, html: page.map { _ in shownHTML } ?? EmailWebView.plain(shown.preview ?? ""), remoteImages: remoteImages || showImagesOnce)
    }

    /// Saves the email exactly as it arrived, as an .eml file any mail app can open.
    private func save() {
        let e = shown
        Task { if let data = await store.original(e, account: item.account) { saving = EmailFile(data: data) } }
    }

    private func reply(all: Bool) {
        let e = shown
        Task {
            let text = await store.text(e, account: item.account)
            compose(ComposeDraft.reply(to: e, account: item.account, all: all, quoting: text, store: store))
        }
    }

    /// Contacts need an account with Contacts access, and a sender with an address.
    private var canAddSender: Bool {
        !shown.sender.email.isEmpty && (store.state(for: item.account)?.client.canContacts ?? false)
    }

    private func addSender() {
        let who = shown.sender
        AddContactRequest(name: who.name ?? "", email: who.email, account: item.account.id).post()
    }

    private func forwardAttached() {
        let e = shown
        Task { if let d = await ComposeDraft.forwardAsAttachment(e, account: item.account, store: store) { compose(d) } }
    }

    private func forward() {
        let e = shown
        Task {
            let text = await store.text(e, account: item.account)
            compose(ComposeDraft.forward(e, account: item.account, quoting: text, store: store))
        }
    }
}

/// An earlier email in the conversation, folded to a card until you open it.
private struct Folded: View {
    let email: Email
    /// Sent by you (one of your addresses), so it shows a paper plane rather than a tray.
    let sent: Bool
    @AppStorage(Gravatar.key) private var pictures = true
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 10) {
            if pictures { Avatar(address: email.sender, size: 24) }
            Text(email.sender.display)
                .font(Look.size(13.5, weight: email.isUnread ? .bold : .medium)).lineLimit(1)
                .layoutPriority(1)
            Text(email.preview ?? "").font(Look.size(13)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if email.isFlagged { Image(systemName: "star.fill").font(.caption).foregroundStyle(Look.star).accessibilityLabel("Starred") }
            if email.hasAttachment == true { Image(systemName: "paperclip").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Attachment") }
            Image(systemName: sent ? "paperplane" : "tray")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel(sent ? Text("Sent") : Text("Received"))
            Text(When.short(email.date))
                .font(Look.size(12, weight: email.isUnread ? .semibold : .regular))
                .foregroundStyle(email.isUnread ? .primary : .secondary)
            if email.isUnread { Circle().fill(Look.accent).frame(width: 7, height: 7).accessibilityLabel("Unread") }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9).fill(scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.18)))
        .contentShape(Rectangle())
    }
}

/// Who sent the email, to whom, and when.
private struct Header: View {
    let email: Email
    let account: Account
    @AppStorage(Gravatar.key) private var pictures = true
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if pictures { Avatar(address: email.sender, size: 40) }
            VStack(alignment: .leading, spacing: 3) {
                // Name and date share the top line; the address sits underneath, so a long name never
                // gets squeezed into a narrow column on iPhone.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(email.sender.display).font(Look.size(14, weight: .semibold)).lineLimit(2)
                    Spacer(minLength: 6)
                    Text(When.long(email.date)).font(Look.size(12)).foregroundStyle(.secondary).lineLimit(1)
                        .layoutPriority(1)
                }
                Text(email.sender.email).font(Look.size(12.5)).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle)
                if let to = email.to, !to.isEmpty {
                    Text("To " + to.map(\.display).joined(separator: ", ")).font(Look.size(12.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                if let cc = email.cc, !cc.isEmpty {
                    Text("Cc " + cc.map(\.display).joined(separator: ", ")).font(Look.size(12.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                // What the masked address it came to is for, and whether the sender matches (Alister, 24 Dec 2026).
                MaskedToNote(email: email, account: account)
                HStack(spacing: 5) { AccountDot(account: account, size: 6); Text(account.label) }
                    .font(Look.size(11.5)).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
        }
    }
}

/// An email as a file (.eml), for Save as.
struct EmailFile: FileDocument {
    static var readableContentTypes: [UTType] { [.emailMessage] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }

    /// The subject, made safe for a file name.
    static func name(for e: Email) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let clean = e.title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        // The .eml goes on the name itself: left to the save panel, the Mac saved it with no extension, so Finder
        // couldn't tell it was an email (Paul, 20 Nov 2026). Long subjects are kept whole up to 200 characters.
        let base = String((clean.isEmpty ? "Email" : clean).prefix(200)).trimmingCharacters(in: .whitespaces)
        return base + ".eml"
    }
}

/// An email in a window of its own (double click it in the list on Mac).
struct MessageWindow: View {
    @EnvironmentObject var store: Store
    let ref: MessageRef
    @State private var fetched: Item?
    @State private var composing: ComposeDraft?
    @State private var missing = false

    /// The live copy from the list when there is one, so stars and read marks stay in step with the main window.
    private var item: Item? {
        store.list.first { $0.account.id == ref.account && $0.email.id == ref.email } ?? fetched
    }

    var body: some View {
        NavigationStack {
            if let item {
                ReadingPane(item: item, compose: { composing = $0 })
            } else if missing {
                Text("This email isn't there any more.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(item?.email.title ?? "Email")
        .composing($composing)
        .task {
            if item == nil {
                fetched = await store.item(ref)
                missing = fetched == nil
            }
        }
    }
}
