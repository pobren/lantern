// First run: add a Fastmail account (Sign in with Fastmail, or an API token), or (smaller, underneath) another JMAP provider with an email
// address and app password. Also Settings, on every device.

import SwiftUI
import AuthenticationServices

struct WelcomeView: View {
    @EnvironmentObject var store: Store
    @State private var kind: ServerKind?
    @State private var other = false

    var body: some View {
        VStack(spacing: 26) {
            Spacer()
            Image("Logo")
                .resizable()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("Welcome to JMAP Connect").font(Look.size(28, weight: .semibold))
                Text("The native mail app for Fastmail. Fast, simple and private.")
                    .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 480)
            }
            VStack(spacing: 12) {
                Button { kind = .fastmail } label: {
                    Label("Add your Fastmail account", systemImage: "plus.circle").frame(maxWidth: .infinity).frame(height: 40)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                if ServerKind.otherProviders {
                    Button { other = true } label: {
                        Label("Use another JMAP provider", systemImage: "server.rack")
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }
                Button { Task { await store.addDemo() } } label: {
                    Label("Try it with sample mail", systemImage: "tray.full")
                }
                .buttonStyle(.borderless)
                .font(.callout)
            }
            .frame(maxWidth: 400)
            ViewThatFits {
                HStack(spacing: 26) { promises }
                VStack(spacing: 8) { promises }
            }
            .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Text("Not affiliated with Fastmail. Fastmail is a trademark of its owner.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.paper)
        .sheet(item: $kind) { k in AddAccountView(kind: k).environmentObject(store) }
        .sheet(isPresented: $other) { OtherAccountView().environmentObject(store) }
        .task {
            if Demo.launchedForScreens && Demo.screen == "other" {
                try? await Task.sleep(nanoseconds: 800_000_000)
                other = true
            }
        }
    }

    @ViewBuilder private var promises: some View {
        Label("Your mail goes straight to your provider", systemImage: "lock")
        Label("New mail arrives instantly", systemImage: "bolt")
    }
}

struct AddAccountView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    let kind: ServerKind
    @State private var address = ""
    @State private var token = ""
    @State private var working = false
    @State private var problem: String?
    /// Fastmail: the API token way, folded away under "Sign in with Fastmail" (Paul, 20 Nov 2026).
    @State private var useToken = false
    /// Fastmail's page opens as soon as this sheet does, so adding Fastmail is one click (Paul, 20 Nov 2026).
    @State private var opened = false

    var body: some View {
        #if os(macOS)
        form
        #else
        // Scrolls on iPhone so nothing is cut off at the half height sheet (Paul, 19 Dec).
        ScrollView { form }
            .scrollDismissesKeyboard(.interactively)
            .presentationDetents([.medium, .large])
        #endif
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add \(kind.name)").font(Look.size(20, weight: .semibold))
            if kind.id == ServerKind.fastmail.id {
                Text("Sign in on Fastmail's own page. JMAP Connect never sees your password.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button { signInWithFastmail() } label: {
                    Group {
                        if working && !useToken { ProgressView().controlSize(.small) }
                        else { Label("Sign in with Fastmail", systemImage: "person.badge.key.fill") }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(working)
                // API tokens used before, kept in iCloud Keychain: still one tap back in.
                let saved = store.savedKeys(kind: kind)
                if !saved.isEmpty { savedButtons(saved, prominent: false) }
                if !useToken {
                    if let problem { problemLabel(problem) }
                    HStack {
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        Spacer()
                        Button { useToken = true; problem = nil } label: { Label("Use an API token instead", systemImage: "key") }
                            .buttonStyle(.borderless).font(.callout)
                    }
                }
            }
            if kind.id != ServerKind.fastmail.id || useToken { tokenWay }
        }
        .padding(24)
        .task {
            guard kind.id == ServerKind.fastmail.id, !opened else { return }
            opened = true
            try? await Task.sleep(nanoseconds: 350_000_000) // let the sheet finish opening first
            signInWithFastmail()
        }
        #if os(macOS)
        .frame(width: 480)
        #endif
    }

    private func problemLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    /// Opens Fastmail's sign in page, then adds the account. A private browser session, so the system doesn't first ask
    /// "JMAP Connect wants to use api.fastmail.com to sign in" (an extra click Paul found annoying, 20 Nov 2026); passwords
    /// and passkeys still fill in from the Keychain.
    private func signInWithFastmail() {
        Task {
            working = true; problem = nil
            defer { working = false }
            let request = FastmailOAuth.start()
            do {
                let back = try await webAuth.authenticate(using: request.url, callbackURLScheme: FastmailOAuth.callbackScheme,
                                                          preferredBrowserSession: .ephemeral)
                let secret = try await FastmailOAuth.finish(back, request: request)
                try await store.addSignedIn(secret: secret)
                dismiss()
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
                // Closed the sign in window: nothing to say.
            } catch FastmailOAuth.Failure.cancelled {
            } catch {
                problem = signInProblem(error)
                if Self.mightBeBasicPlan(error) { problem = signInProblem(error) + "\n\n" + String(localized: Self.basicPlanHint) }
            }
        }
    }

    /// Fastmail's Basic plans (personal and business) can't connect to other apps: no API tokens, and Fastmail turns
    /// the sign in away. Fastmail doesn't say "Basic" when it does, so any refused Fastmail sign in adds this
    /// (Bburg's community question, 6 Dec 2026). Matches jmapconnect.app/help/#basic-plan.
    static let basicPlanHint: String.LocalizationValue = "On Fastmail's Basic plan? Basic accounts can't connect to other apps, including JMAP Connect. Move to a plan above Basic in Fastmail, under Settings, then Billing & Plan."

    static func mightBeBasicPlan(_ error: Error) -> Bool {
        if let e = error as? FastmailOAuth.Failure, case .refused = e { return true }
        guard let e = error as? JMAPError else { return false }
        switch e {
        case .signIn, .fastmailSignIn: return true
        default: return false
        }
    }

    /// Keys this person used before, kept in their iCloud Keychain: no new key needed.
    @ViewBuilder private func savedButtons(_ saved: [SavedKeys.Saved], prominent: Bool) -> some View {
        ForEach(saved) { k in
            let button = Button {
                Task {
                    working = true; problem = nil
                    do { try await store.add(saved: k); dismiss() }
                    catch { problem = signInProblem(error) }
                    working = false
                }
            } label: {
                Label("Sign back in as \(k.username)", systemImage: "key.fill").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(working)
            if prominent { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
        }
    }

    @ViewBuilder private var tokenWay: some View {
        VStack(alignment: .leading, spacing: 16) {
            if kind.id == ServerKind.fastmail.id { Divider() }
            let saved = kind.id == ServerKind.fastmail.id ? [] : store.savedKeys(kind: kind)
            if !saved.isEmpty {
                savedButtons(saved, prominent: true)
                Text("Or use a new key:").font(.callout).foregroundStyle(.secondary)
            }
            Text(kind.tokenHelp).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if kind.sessionURL.isEmpty {
                TextField(kind.id == "mailapp" ? "Mail App address, such as mail.yourdomain.com" : "JMAP session address", text: $address)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
            SecureField("API token", text: $token).textFieldStyle(.roundedBorder)
            if let problem { problemLabel(problem) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    Task {
                        working = true; problem = nil
                        do { try await store.add(kind: kind, address: address, token: token); dismiss() }
                        catch { problem = signInProblem(error) }
                        working = false
                    }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Label("Add account", systemImage: "checkmark") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(token.isEmpty || (kind.sessionURL.isEmpty && address.isEmpty) || working)
            }
        }
    }
}

/// Stalwart, Thundermail, Mailbux, Cyrus or any other JMAP server: pick the provider, then email address and
/// app password. The server's address is only asked for where it can't be known (self hosted servers), and even
/// then it can be left empty to find it from the email address.
struct OtherAccountView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var provider = ServerKind.providers[0]
    @State private var email = ""
    @State private var password = ""
    @State private var server = ""
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        #if os(macOS)
        form
        #else
        // Scrolls on iPhone so the top (Sign back in buttons) is never cut off at the half height sheet (Paul, 19 Dec).
        ScrollView { form }
            .scrollDismissesKeyboard(.interactively)
            .presentationDetents([.medium, .large])
        #endif
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add another JMAP provider").font(Look.size(20, weight: .semibold))
            let saved = store.savedKeys(kinds: ServerKind.providers)
            if !saved.isEmpty {
                ForEach(saved) { k in
                    Button {
                        Task {
                            working = true; problem = nil
                            do { try await store.add(saved: k); dismiss() }
                            catch { problem = signInProblem(error) }
                            working = false
                        }
                    } label: {
                        Label("Sign back in as \(k.username)", systemImage: "key.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(working)
                }
                Text("Or add a new account:").font(.callout).foregroundStyle(.secondary)
            }
            Picker("Provider", selection: $provider) {
                ForEach(ServerKind.providers) { Text($0.name).tag($0) }
            }
            .onChange(of: provider) { _, _ in problem = nil }
            if provider.offersBrowserSignIn && !ServerKind.refusesBrowserSignIn(email) && !ServerKind.refusesBrowserSignIn(server) {
                // Thundermail, Mailbux and other Stalwart servers have their own sign in page (1.4): no app password needed.
                Button { signInWithBrowser() } label: {
                    Label(provider.asksServer ? String(localized: "Sign in with your browser") : String(localized: "Sign in with \(provider.name)"),
                          systemImage: "person.badge.key.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(working || (provider.asksServer && email.isEmpty && server.isEmpty))
                Group {
                    if provider.asksServer {
                        Text("Enter your email address (or the server) first. If your server has no sign in page, use an app password below.")
                    } else {
                        Text("Or use your email address and an app password:")
                    }
                }
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(provider.tokenHelp).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let help = provider.passwordHelp {
                Link(destination: help) { Label("How to create an app password", systemImage: "questionmark.circle") }
                    .font(.callout)
            }
            TextField("Email address", text: $email)
                .textFieldStyle(.roundedBorder)
                .textContentType(.username)
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            SecureField(provider.id == ServerKind.mailApp.id ? "API key" : "App password", text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
            if provider.asksServer {
                TextField(provider.id == ServerKind.mailApp.id ? "Mail App address, such as mail.example.com" : "Server, such as mail.example.com (optional)", text: $server)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button { dismiss() } label: { Label("Cancel", systemImage: "xmark") }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    Task {
                        working = true; problem = nil
                        do {
                            try await store.add(kind: provider, email: email, password: password, server: provider.asksServer ? server : "")
                            dismiss()
                        } catch { problem = signInProblem(error) }
                        working = false
                    }
                } label: {
                    if working { ProgressView().controlSize(.small) } else { Label("Add account", systemImage: "checkmark") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty || (email.isEmpty && server.isEmpty) || (provider.id == ServerKind.mailApp.id && server.isEmpty) || working)
            }
            Text("Your mail goes straight between this device and your provider. Not affiliated with any provider.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 480)
        #endif
    }

    /// Finds the server's own sign in page, opens it, then adds the account with the tokens it gives.
    private func signInWithBrowser() {
        Task {
            working = true; problem = nil
            defer { working = false }
            let kind = provider
            let sessions = await Store.sessions(kind: kind, email: email, server: kind.asksServer ? server : "")
            guard !sessions.isEmpty else { problem = signInProblem(JMAPError.needServer); return }
            // Found from the address (an own domain on Kagi Mail, say) but its sign in page turns us away: say so now.
            if sessions.contains(where: { ServerKind.refusesBrowserSignIn($0) }) { problem = signInProblem(ServerOAuth.Failure.none); return }
            guard let found = await ServerOAuth.discover(sessions: sessions) else { problem = signInProblem(ServerOAuth.Failure.none); return }
            let request = ServerOAuth.start(found.server, hint: email.trimmingCharacters(in: .whitespacesAndNewlines))
            do {
                let back = try await webAuth.authenticate(using: request.url, callbackURLScheme: FastmailOAuth.callbackScheme,
                                                          preferredBrowserSession: .ephemeral)
                let secret = try await ServerOAuth.finish(back, request: request, server: found.server)
                try await store.addSignedIn(secret: secret, kind: kind, sessions: found.sessions,
                                            typedEmail: email.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            } catch FastmailOAuth.Failure.cancelled {
            } catch {
                problem = signInProblem(error)
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    /// Opened from the Get started box on iPhone and iPad: shows just that page.
    var start: SettingsStart? = nil
    @AppStorage(Store.labelsKey) private var showLabels = false
    @AppStorage(SentSound.key) private var sentSound = true
    @State private var adding: ServerKind?
    @State private var addingOther = false
    @State private var masking: AccountState?
    @State private var away: AccountState?
    @State private var removing: AccountState?
    /// Test connection (1.9, Core/echo): which account is being tested, and what it found.
    @State private var testing: String?
    @State private var tested: (title: String, message: String)?
    #if os(macOS)
    @State private var pane: MacPane? = .notifications
    #endif
    /// Search settings (Paul, 2 Jan 2027).
    @State private var query = ""
    private var found: [SettingsSearch.Entry] { SettingsSearch.find(query, fastmail: hasFastmailTools, onlyFastmail: onlyFastmail) }
    private var hasFastmailTools: Bool { store.accounts.contains { $0.account.kind == "fastmail" || $0.client.canMasked || $0.client.canVacation } }

    private func remove(forgetKey: Bool) {
        guard let s = removing else { return }
        removing = nil
        store.remove(s, forgetKey: forgetKey)
        #if os(iOS)
        Task { await InstantAlerts.shared.sync(store) }
        #endif
    }
    @AppStorage("remoteImages") private var remoteImages = true
    @AppStorage(Gravatar.key) private var gravatar = true
    @AppStorage(ListStyle.key) private var listStyle = ListStyle.comfortable
    @AppStorage(Conversations.key) private var grouped = true
    @AppStorage(TextSize.key) private var textSize = TextSize.standard
    @AppStorage(Theme.key) private var theme = Theme.blue
    @AppStorage(Spotlight.key) private var spotlight = true
    @AppStorage(Trackers.key) private var blockTrackers = true
    @AppStorage(NewslettersModel.key) private var newsletterManager = true
    @AppStorage(Notifier.enabledKey) private var notify = true
    @AppStorage(Notifier.badgeKey) private var badge = true
    #if os(iOS)
    @AppStorage(InstantAlerts.enabledKey) private var instant = false
    @ObservedObject private var alerts = InstantAlerts.shared
    #endif

    var body: some View {
        #if os(iOS)
        Group {
            if let start {
                NavigationStack {
                    Group {
                        switch start {
                        case .notifications: page("Notifications") { notifications }
                        case .accounts: page("Accounts") { Section { accounts } }
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                        }
                    }
                }
            } else {
                full
            }
        }
        .sheet(item: $masking) { s in MaskedEmailView(state: s) }
        .sheet(item: $away) { s in OutOfOfficeView(state: s) }
        .sheet(item: $adding) { k in AddAccountView(kind: k).environmentObject(store) }
        .sheet(isPresented: $addingOther) { OtherAccountView().environmentObject(store) }
        #else
        mac
        #endif
    }

    #if os(iOS)
    private var full: some View {
        NavigationStack {
            List {
              if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    ForEach(found) { e in
                        NavigationLink { destination(e.page) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(e.title))
                                Text(LocalizedStringKey(e.page.title)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if found.isEmpty { Text("No settings match").foregroundStyle(.secondary) }
                }
              } else {
                Section {
                    NavigationLink { page("Notifications") { notifications } } label: { Row(title: "Notifications", icon: "bell.badge.fill", tint: .red, detail: alertsDetail) }
                    NavigationLink { page("Sending and signatures") { sending; addresses; LargeFilesSection() } } label: { Row(title: "Sending and signatures", icon: "paperplane.fill", tint: Look.accent) }
                    NavigationLink { page("Reading") { reading } } label: { Row(title: "Reading", icon: "eye.fill", tint: .teal) }
                    NavigationLink { page("Security and sign in") { security } } label: { Row(title: "Security and sign in", icon: "lock.shield.fill", tint: .blue) }
                    NavigationLink { page("Appearance") { AppearanceSettings() } } label: { Row(title: "Appearance", icon: "paintpalette.fill", tint: .purple, detail: theme.name.localised) }
                    NavigationLink { page("Offline") { OfflineSection() } } label: { Row(title: "Offline", icon: "arrow.down.circle.fill", tint: .green) }
                    if WatchLink.shared.watchReady {
                        NavigationLink { WatchSettingsPage().environmentObject(store) } label: { Row(title: "Apple Watch", icon: "applewatch", tint: .orange) }
                    }
                }
                fastmailTools
                Section("Accounts") { accounts }
                Section {
                    Link(destination: Community.new(.bug)) { Row(title: "Report a problem", icon: "ladybug.fill", tint: .pink, opens: true) }
                    Link(destination: Community.new(.idea)) { Row(title: "Suggest an idea", icon: "lightbulb.fill", tint: .yellow, opens: true) }
                    Link(destination: Community.home) { Row(title: "Ask the community", icon: "person.3.fill", tint: .blue, opens: true) }
                } header: { Text("Help") } footer: {
                    Text("Opens the JMAP Connect community, where people help each other and we answer.")
                }
                Section { about }
              }
            }
            .searchable(text: $query, prompt: Text("Search settings"))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
    }
    #else
    private var mac: some View {
        // Like System Settings on the Mac: a sidebar of coloured icons, and each page opens with a large icon,
        // its name and a line on what it's for. (Paul: the old tabs looked plain and half done.)
        NavigationSplitView {
            List(selection: $pane) {
                // Small, softer icons like System Settings, and short names so nothing is cut off.
                // (Paul: the colours were too bold and the names were truncated.)
                ForEach(macPanes) { p in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p == .fastmail && !onlyFastmail ? "Extras" : p.short)
                            // While searching, each page lists the settings on it that match.
                            let here = found.filter { $0.page.rawValue == p.rawValue }
                            if !here.isEmpty {
                                Text(here.map { String(localized: String.LocalizationValue($0.title)) }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                    } icon: {
                        Image(systemName: p.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(p.tint.opacity(0.85)))
                    }
                    .tag(p)
                }
            }
            .overlay {
                if macPanes.isEmpty { Text("No settings match").foregroundStyle(.secondary) }
            }
            .searchable(text: $query, placement: .sidebar, prompt: Text("Search settings"))
            .onChange(of: query) {
                // Open the first page that has a match, so what you searched for is on screen.
                if let first = macPanes.first, pane.map({ !macPanes.contains($0) }) ?? true { pane = first }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            let p = pane ?? .notifications
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: p.icon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(p.tint)
                        .frame(width: 44, height: 44)
                        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.tint.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(p.title).font(.title2.weight(.semibold))
                        Text(p.blurb).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 4)
                Form { macPage(p) }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
            }
            .navigationTitle(p.title)
        }
        .frame(width: 780, height: 560)
        .sheet(item: $masking) { s in MaskedEmailView(state: s) }
        .sheet(item: $away) { s in OutOfOfficeView(state: s) }
        .sheet(item: $adding) { k in AddAccountView(kind: k).environmentObject(store) }
        .sheet(isPresented: $addingOther) { OtherAccountView().environmentObject(store) }
        // The Get started box asks for a page.
        .onReceive(NotificationCenter.default.publisher(for: .lanternSettingsPane)) { note in
            switch note.object as? SettingsStart {
            case .notifications: pane = .notifications
            case .accounts: pane = .accounts
            case nil: break
            }
        }
    }
    #endif

    // MARK: Pages

    #if os(macOS)
    /// The pages in the sidebar: all of them, or while searching only those with a match.
    private var macPanes: [MacPane] {
        let all = MacPane.allCases.filter { $0 != .fastmail || hasFastmail }
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return all }
        let pages = Set(found.map(\.page.rawValue))
        return all.filter { pages.contains($0.rawValue) }
    }

    private var hasFastmail: Bool { store.accounts.contains { $0.account.kind == "fastmail" || $0.client.canVacation } }

    @ViewBuilder private func macPage(_ p: MacPane) -> some View {
        switch p {
        case .notifications: notifications
        case .sending: sending; addresses; LargeFilesSection()
        case .reading: reading
        case .security: security
        case .appearance: AppearanceSettings()
        case .offline: OfflineSection()
        case .fastmail: fastmailTools
        case .accounts: Section("Accounts") { accounts }; Section { about }
        }
    }
    #endif

    #if os(iOS)
    private func page<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func destination(_ p: SettingsSearch.Page) -> some View {
        switch p {
        case .notifications: page("Notifications") { notifications }
        case .sending: page("Sending and signatures") { sending; addresses; LargeFilesSection() }
        case .reading: page("Reading") { reading }
        case .security: page("Security and sign in") { security }
        case .appearance: page("Appearance") { AppearanceSettings() }
        case .offline: page("Offline") { OfflineSection() }
        case .fastmail: page(onlyFastmail ? "Fastmail" : "Extras") { fastmailTools }
        case .accounts: page("Accounts") { Section("Accounts") { accounts }; Section { about } }
        case .watch: WatchSettingsPage().environmentObject(store)
        }
    }

    private var alertsDetail: String {
        if !notify { return "Off" }
        return instant ? "Instant" : "On"
    }
    #endif

    /// A settings row with a coloured icon, the way iOS Settings looks.
    private struct Row: View {
        let title: String
        let icon: String
        let tint: Color
        var detail: String? = nil
        /// Shows a chevron: tapping the row opens something (Masked Email, Out of office).
        var opens = false
        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint))
                Text(title).foregroundStyle(.primary)
                Spacer()
                if let detail { Text(detail).foregroundStyle(.secondary) }
                if opens {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private var notifications: some View {
        Section {
            Toggle("Tell me about new mail", isOn: $notify)
                .onChange(of: notify) { _, on in if on { Task { await Notifier.ask() } } }
            Toggle("Unread count on the app icon", isOn: $badge)
                .onChange(of: badge) { _, _ in Notifier.badge(store.unreadInboxes) }
        } header: { Text("New mail") }
        if notify && !store.accounts.isEmpty {
            Section {
                ForEach(store.accounts) { s in AlertFolderPicker(state: s, named: store.accounts.count > 1) }
            } header: { Text("Folders") } footer: {
                #if os(iOS)
                Text("Only these folders alert you. With instant alerts, mail that rules file in other folders still comes in quietly, with no sound, and waits in Notification Centre.")
                #else
                Text("Only these folders tell you about new mail.")
                #endif
            }
        }
        VIPSettings()
        #if os(iOS)
        Section {
            Toggle("Instant alerts", isOn: $instant)
                .disabled(!notify)
                .onChange(of: instant) { _, _ in Task { await alerts.sync(store) } }
            if instant {
                if alerts.working { ProgressView().controlSize(.small) }
                if !alerts.status.isEmpty { Text(alerts.status).font(.footnote).foregroundStyle(.secondary) }
            }
        } header: { Text("Instant alerts") } footer: {
            Text(instant
                 ? "Your mail server tells our relay the moment mail arrives, and the relay wakes this device. Your email never passes through us: the server encrypts the notice for this device, which then fetches the sender and subject from the server itself."
                 : "Without instant alerts, iPhone and iPad check for mail in the background when iOS allows, usually every 15 minutes or so.")
        }
        #else
        MacBackgroundSettings()
        #endif
    }

    @ViewBuilder private var sending: some View {
        Section {
            UndoSendSetting()
        } footer: {
            Text("After you press Send, there's an Undo button for this long. Your mail server holds the email meanwhile, so it still goes if you close the app.")
        }
        #if os(iOS)
        Section {
            Toggle(isOn: $sentSound) { Label("Sound when sending", systemImage: "speaker.wave.2") }
        } footer: {
            Text("The whoosh as an email goes. The silent switch mutes it too.")
        }
        #endif
        Section {
            Toggle(isOn: $showLabels) { Label("I use labels, not folders", systemImage: "tag") }
        } footer: {
            Text("Fastmail uses folders unless you switch to labels in its settings. Turn this on if you use labels, and the More menu gets a Labels list for adding and removing them.")
        }
        let several = store.accounts.filter { $0.identities.count > 1 }
        if !several.isEmpty {
            Section {
                ForEach(several) { s in
                    Picker(store.accounts.count > 1 ? "New emails from (\(s.account.label))" : "New emails from",
                           selection: Binding(get: { store.defaultIdentity(s)?.id ?? "" },
                                              set: { store.setDefaultIdentity($0, account: s.account) })) {
                        ForEach(s.identities) { Text($0.email).tag($0.id) }
                    }
                    #if os(iOS)
                    .pickerStyle(.navigationLink)
                    #endif
                }
            } header: { Text("Sending") } footer: {
                Text("Replies go out from the address the email was sent to, when you can send from it.")
            }
        }
    }

    @ViewBuilder private var addresses: some View {
        Section {
            AddressSettings()
        } header: { Text("Signature and Reply to") } footer: {
            Text(onlyFastmail ? "Saved to your Fastmail account, so they match on the web and in other apps." : "Saved to your mail account, so they match on the web and in other apps.")
        }
    }

    @ViewBuilder private var reading: some View {
        Section {
            Picker(selection: $listStyle) {
                Label("Comfortable", systemImage: "list.bullet.below.rectangle").tag(ListStyle.comfortable)
                Label("Compact", systemImage: "list.dash").tag(ListStyle.compact)
            } label: {
                Label("Email list", systemImage: "list.bullet")
            }
        } footer: {
            Text("Compact shows just the sender and subject, so more emails fit on screen.")
        }
        Section {
            Toggle(isOn: $grouped) { Label("Group into conversations", systemImage: "bubble.left.and.bubble.right") }
                .onChange(of: grouped) { Task { await store.reloadList() } }
        } footer: {
            Text("Shows each conversation once, with who's in it and how many emails it holds. Turn off to see every email on its own.")
        }
        Section {
            Picker(selection: $textSize) {
                Text("Smaller").tag(TextSize.smaller)
                Text("Standard").tag(TextSize.standard)
                Text("Larger").tag(TextSize.larger)
                Text("Largest").tag(TextSize.largest)
            } label: {
                Label("Text size", systemImage: "textformat.size")
            }
        } footer: {
            #if os(iOS)
            Text("Starts from the text size you chose for this device in Settings, Display and Brightness.")
            #endif
        }
        Section {
            Toggle("Show sender pictures", isOn: $gravatar)
        } footer: {
            Text("Each sender's Gravatar picture, or their initials. Turn this off for a tidier list.")
        }
        Section {
            Toggle(isOn: $spotlight) { Label("Find mail in Spotlight", systemImage: "magnifyingglass") }
                .onChange(of: spotlight) { _, on in
                    if on { Task { for s in store.accounts { await store.remember(s) } } } else { Spotlight.forget() }
                }
        } footer: {
            Text("Emails saved on this device show up when you search with Spotlight. The index stays on this device.")
        }
        Section {
            Toggle(isOn: $newsletterManager) { Label("Newsletter manager", systemImage: "newspaper") }
        } footer: {
            Text("Adds Newsletters to the sidebar: every mailing list that's emailed you lately, how often it sends and how much you read, with Unsubscribe and Archive all.")
        }
        PrivateAISetting()
    }

    /// Security and sign in (Paul, 2 Jan 2027: "a separate settings option for Security & Login"): locking the app,
    /// what senders can learn when you open their email, and (on the Mac) which AI apps can read your mail.
    @ViewBuilder private var security: some View {
        AppLockSetting()
        Section {
            Toggle(isOn: $blockTrackers) { Label("Block trackers", systemImage: "eye.trianglebadge.exclamationmark") }
        } footer: {
            Text("Takes out the hidden pictures that tell senders when and where you opened their email, and says how many were blocked. Done on this device.")
        }
        Section {
            Toggle("Load pictures from the web", isOn: $remoteImages)
        } footer: {
            Text("Turn this off to stop senders seeing when you open their emails. You can still show pictures on any email.")
        }
        #if os(macOS)
        MCPSection()
        #endif
    }

    @ViewBuilder private var fastmailTools: some View {
        let fastmail = store.accounts.filter { $0.account.kind == "fastmail" || $0.client.canMasked }
        let canAway = store.accounts.filter { $0.client.canVacation }
        if !fastmail.isEmpty || !canAway.isEmpty {
            Section {
                // Separate ids for the two lists: with the same account id twice, the Mac drew Masked Email twice.
                ForEach(fastmail, id: \.maskKey) { s in
                    Button { masking = s } label: {
                        Row(title: store.accounts.count > 1 ? String(localized: "Masked Email, \(s.account.label)") : "Masked Email", icon: "theatermasks.fill", tint: .indigo, opens: true)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(canAway, id: \.awayKey) { s in
                    Button { away = s } label: {
                        Row(title: store.accounts.count > 1 ? String(localized: "Out of office, \(s.account.label)") : "Out of office", icon: "airplane.departure", tint: .orange, opens: true)
                    }
                    .buttonStyle(.plain)
                }
            } header: { Text(onlyFastmail ? "Fastmail" : "Extras") } footer: {
                if fastmail.isEmpty {
                    Text("Out of office replies are saved on your mail server, so they work with every device switched off.")
                } else {
                    Text(onlyFastmail
                         ? "Masked Email makes a private address for each website. Out of office replies are saved in Fastmail, so they work with every device switched off."
                         : "Masked Email makes a private address for each website. Out of office replies are saved on your mail server, so they work with every device switched off.")
                }
            }
        }
    }

    @ViewBuilder private var accounts: some View {
        ForEach(store.accounts) { s in
            HStack(spacing: 12) {
                AccountDot(account: s.account, size: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(s.account.username.isEmpty ? s.account.kindName : s.account.username).lineLimit(1)
                    Text(s.account.kindName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if testing == s.id {
                    ProgressView().controlSize(.small)
                } else if s.account.kind != Demo.kind {
                    Button { test(s) } label: { Label("Test connection", systemImage: "antenna.radiowaves.left.and.right") }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Test connection")
                    .accessibilityLabel("Test connection for \(s.account.label)")
                }
                Button(role: .destructive) { removing = s } label: { Label("Remove", systemImage: "minus.circle") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.red)
                .accessibilityLabel("Remove \(s.account.label)")
            }
        }
        Color.clear.frame(height: 0)
            .alert(tested?.title ?? "", isPresented: Binding(get: { tested != nil }, set: { if !$0 { tested = nil } })) {
                Button("OK", role: .cancel) { tested = nil }
            } message: {
                Text(tested?.message ?? "")
            }
            .confirmationDialog("Remove \(removing?.account.label ?? "this account")?",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button(role: .destructive) { remove(forgetKey: false) } label: { Label("Remove, keep the key", systemImage: "minus.circle") }
                Button(role: .destructive) { remove(forgetKey: true) } label: { Label("Remove and forget the key", systemImage: "key.slash") }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                Text(onlyFastmail
                     ? "Your mail stays in Fastmail. Keep the key and you can sign back in with one tap, here or on your other devices. Forget it and you'll need a new key next time."
                     : "Your mail stays with your provider. Keep the key and you can sign back in with one tap, here or on your other devices. Forget it and you'll need a new key next time.")
            }
        Button { adding = .fastmail } label: { Label("Add a Fastmail account", systemImage: "plus.circle.fill") }
        if ServerKind.otherProviders {
            Button { addingOther = true } label: { Label("Add another JMAP provider", systemImage: "server.rack") }
        }
    }

    /// Signs in afresh and bounces a message off the server (Core/echo), then says plainly how it went.
    private func test(_ s: AccountState) {
        testing = s.id
        Task {
            let r = await s.client.testConnection()
            testing = nil
            if r.ok {
                let offers = r.server.isEmpty ? "" : String(localized: " Your server offers \(r.server).")
                tested = (String(localized: "Connected"), String(localized: "\(s.account.label) answered in \(r.milliseconds) ms.") + offers)
            } else {
                tested = (String(localized: "Couldn't connect"), r.detail ?? String(localized: "Your mail server didn't answer."))
            }
        }
    }

    /// Every real account is Fastmail (or there are none yet), so Fastmail wording fits.
    private var onlyFastmail: Bool {
        store.accounts.allSatisfy { $0.account.kind == ServerKind.fastmail.id || $0.account.kind == Demo.kind }
    }

    private var about: some View {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
        return HStack {
            Text("JMAP Connect")
            Spacer()
            Text("Version \(version)").foregroundStyle(.secondary)
        }
    }
}

/// How much mail is kept on the device for reading and searching offline, the space it takes, and clearing it.
struct OfflineSection: View {
    @EnvironmentObject var store: Store
    @AppStorage(Store.offlineMonthsKey) private var months = Store.offlineMonths
    @State private var size: Int64?
    @State private var clearing = false

    var body: some View {
        Section("Offline") {
            Picker("Keep full emails for", selection: $months) {
                Text("1 month").tag(1)
                Text("3 months").tag(3)
                Text("12 months").tag(12)
                Text("All mail").tag(0)
            }
            .onChange(of: months) { _, _ in store.offlineWindowChanged(); Task { await measure() } }
            HStack {
                Text("Space used on this device")
                Spacer()
                Text(size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Working it out")
                    .foregroundStyle(.secondary)
            }
            Button(role: .destructive) {
                clearing = true
                Task { await store.clearSaved(); await measure(); clearing = false }
            } label: { Label(clearing ? "Clearing" : "Clear saved mail", systemImage: "trash") }
            .disabled(clearing)
            Text("Every email's sender, subject and preview is kept so lists and search work offline, plus the full text of emails from the time above and any attachments you've opened. Full emails download on Wi-Fi only. Saved mail stays on this device, isn't backed up to iCloud, and downloads again after clearing.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await measure() }
    }

    private func measure() async { size = await store.savedSize() }
}

/// One address's signature, edited in place and saved to the account when you press Save.
/// One dropdown of every sending address, then the chosen one's Reply to address and signature.
struct AddressSettings: View {
    @EnvironmentObject var store: Store
    @State private var chosen = ""

    private var all: [(key: String, account: Account, identity: Identity)] {
        store.accounts.flatMap { s in s.identities.map { ("\(s.account.id)|\($0.id)", s.account, $0) } }
    }

    var body: some View {
        let list = all
        if list.isEmpty {
            Text("Your sending addresses show here once your account has loaded.").font(.caption).foregroundStyle(.secondary)
        } else {
            let key = list.contains { $0.key == chosen } ? chosen : list[0].key
            Picker("Address", selection: Binding(get: { key }, set: { chosen = $0 })) {
                ForEach(list, id: \.key) { item in
                    Text(store.accounts.count > 1 ? "\(item.identity.email), \(item.account.label)" : item.identity.email).tag(item.key)
                }
            }
            #if os(iOS)
            .pickerStyle(.navigationLink)
            #endif
            if let item = list.first(where: { $0.key == key }) {
                SignatureRow(identity: item.identity, account: item.account).id(key)
            }
        }
    }
}

struct SignatureRow: View {
    @EnvironmentObject var store: Store
    let identity: Identity
    let account: Account
    @State private var text = ""
    @State private var replyTo = ""
    @State private var saving = false

    private var changed: Bool { text != (identity.textSignature ?? "") || replyTo != identity.replyToText }

    // Rows of the settings list, like iOS Settings: Reply to on one line, the signature in its own box-free row,
    // and Save underneath. (Paul: the old page had pickers wrapping under their labels and a box in a box.)
    var body: some View {
        Group {
            LabeledContent("Reply to") {
                TextField("Same address", text: $replyTo)
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Signature").font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(Look.size(15))
                    .frame(minHeight: 110)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, -5)
            }
            .padding(.vertical, 4)
            Button {
                Task {
                    saving = true
                    if replyTo != identity.replyToText { _ = await store.saveReplyTo(replyTo, identity: identity, account: account) }
                    if text != (identity.textSignature ?? "") { await store.saveSignature(text, identity: identity, account: account) }
                    saving = false
                }
            } label: {
                HStack {
                    Spacer()
                    if saving { ProgressView().controlSize(.small) } else { Label("Save", systemImage: "checkmark") }
                    Spacer()
                }
            }
            .disabled(saving || !changed)
        }
        .onAppear { text = identity.textSignature ?? ""; replyTo = identity.replyToText }
    }
}

private extension AccountState {
    var maskKey: String { "mask-" + id }
    var awayKey: String { "away-" + id }
}


/// Plain words for the sign-in errors people actually hit, so the sheet doesn't show the system's long TLS text.
func signInProblem(_ error: Error) -> String {
    if let u = error as? URLError {
        switch u.code {
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return "The server's security certificate isn't valid, so JMAP Connect won't connect. Check the server address, or ask whoever runs the server to fix its certificate."
        case .cannotFindHost, .dnsLookupFailed:
            return "Couldn't find that server. Check the address."
        case .notConnectedToInternet, .networkConnectionLost:
            return "You're offline. Check your connection and try again."
        case .timedOut, .cannotConnectToHost:
            return "The server didn't answer. Check the address, or try again in a moment."
        default: break
        }
    }
    return error.localizedDescription
}

#if os(macOS)
/// The pages of Settings on the Mac, each with its own icon and colour.
enum MacPane: String, CaseIterable, Identifiable, Hashable {
    case notifications, sending, reading, security, appearance, offline, fastmail, accounts
    var id: String { rawValue }
    /// The sidebar name: short enough never to be cut off.
    var short: String { self == .sending ? "Sending" : self == .security ? "Security" : title }

    var title: String {
        switch self {
        case .notifications: return "Notifications"
        case .sending: return "Sending and signatures"
        case .reading: return "Reading"
        case .security: return "Security and sign in"
        case .appearance: return "Appearance"
        case .offline: return "Offline"
        case .fastmail: return "Fastmail"
        case .accounts: return "Accounts"
        }
    }
    var icon: String {
        switch self {
        case .notifications: return "bell.badge.fill"
        case .sending: return "paperplane.fill"
        case .reading: return "eye.fill"
        case .security: return "lock.shield.fill"
        case .appearance: return "paintpalette.fill"
        case .offline: return "arrow.down.circle.fill"
        case .fastmail: return "theatermasks.fill"
        case .accounts: return "person.crop.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .notifications: return .red
        case .sending: return Look.accent
        case .reading: return .teal
        case .security: return .blue
        case .appearance: return .purple
        case .offline: return .green
        case .fastmail: return .indigo
        case .accounts: return .gray
        }
    }
    var blurb: String {
        switch self {
        case .notifications: return "How JMAP Connect tells you about new mail."
        case .sending: return "Who your emails come from, where replies go, your signatures and large files."
        case .reading: return "Your email list, conversations, text size and sender photos."
        case .security: return "Locking the app, trackers and pictures, and which AI apps can read your email."
        case .appearance: return "Your colour, background, sidebar and how emails look in dark mode."
        case .offline: return "Mail kept on this Mac, so you can read and search without a connection."
        case .fastmail: return "Masked Email and Out of office, saved in your Fastmail account."
        case .accounts: return "The accounts on this Mac, and the app version."
        }
    }
}
#endif

/// Which folders tell you about new mail, for one account: the Inbox unless you pick others.
private struct AlertFolderPicker: View {
    @ObservedObject var state: AccountState
    let named: Bool
    @State private var chosen: Set<String> = []
    @State private var open = false

    private var folders: [FolderEntry] { AlertFolders.offered(state.tree) }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            ForEach(folders) { f in
                Toggle(isOn: Binding(get: { chosen.contains(f.box.id) }, set: { on in
                    if on { chosen.insert(f.box.id) } else { chosen.remove(f.box.id) }
                    save()
                })) {
                    Label(f.box.name, systemImage: f.box.icon)
                        .padding(.leading, CGFloat(f.depth) * 16)
                }
            }
        } label: {
            HStack {
                if named { Text("Alerts for \(state.account.label)") } else { Text("Alert me about") }
                Spacer()
                Text(summary).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: load)
        .onChange(of: state.mailboxes) { _, _ in load() }
    }

    private var summary: String {
        let inbox = state.box("inbox")?.id
        if chosen.isEmpty { return String(localized: "No folders") }
        if let inbox, chosen == [inbox] { return String(localized: "Inbox only") }
        return String(localized: "\(chosen.count) folders")
    }

    private func load() {
        chosen = Set(AlertFolders.chosen(state.id) ?? [state.box("inbox")?.id].compactMap { $0 })
    }

    private func save() {
        // Kept in folder order, dropping any folder that has since gone.
        let ids = folders.map(\.box.id).filter { chosen.contains($0) }
        AlertFolders.set(ids, account: state.id, inbox: state.box("inbox")?.id)
    }
}
