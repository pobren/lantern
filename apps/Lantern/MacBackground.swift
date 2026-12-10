// New mail alerts on the Mac with the window closed (Paul, 10 Dec 2026).
//
// The Mac app hears about new mail the moment it arrives over the server's live push channel, but only while it's
// running. So, as Apple's Mail does, it can keep running with every window closed: a small envelope in the menu bar
// shows the unread count and opens the app, and Open at login starts it quietly when the Mac starts. Nothing goes
// through us: the Mac keeps its own live link to the mail server, so it works with every JMAP server.

#if os(macOS)
import SwiftUI
import AppKit
import ServiceManagement

@MainActor
enum MacBackground {
    /// Show the envelope in the menu bar (on by default).
    static let menuBarKey = "menuBarExtra"

    static var menuBar: Bool { UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true }

    /// Whether the Mac starts JMAP Connect when you log in. Asked of the system each time, since you can also
    /// switch it off in System Settings > General > Login Items.
    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    /// Turns Open at login on or off. Returns a line to show if macOS wants you to allow it first.
    @discardableResult
    static func setOpensAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return String(localized: "Allow JMAP Connect in System Settings > General > Login Items.")
            }
            return error.localizedDescription
        }
        return SMAppService.mainApp.status == .requiresApproval
            ? String(localized: "Allow JMAP Connect in System Settings > General > Login Items.") : nil
    }

    /// True when macOS started the app because you logged in, so no window needs to open.
    static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    private static var activity: NSObjectProtocol?

    /// Starts the mail as soon as the app opens, window or not, and stops macOS from quietly closing the app while
    /// no window is open (it may do that to apps it thinks are idle), so alerts keep coming.
    static func start(_ store: Store) {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.automaticTerminationDisabled, .suddenTerminationDisabled],
                                                             reason: "Listening for new mail")
        }
        guard store.hasAccounts else { return }
        Task { await store.start() }
    }

    /// Opened at login: start the mail and put away the window SwiftUI opens on launch.
    static func quietStart(_ store: Store) {
        start(store)
        guard launchedAtLogin, store.hasAccounts else { return }
        // SwiftUI opens its window just after launch, so wait a moment before putting it away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            for w in NSApp.windows where w.isVisible && w.canBecomeMain { w.close() }
        }
    }

    /// Brings the main window forward, opening one if every window was closed.
    static func showMain(_ openWindow: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { ($0.identifier?.rawValue ?? "").hasPrefix(mainWindow) && $0.canBecomeMain }) {
            w.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: mainWindow)
        }
    }

    static let mainWindow = "main"
}

/// The envelope in the menu bar: the unread count, and a short menu.
struct MenuBarLabel: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let unread = store.unreadInboxes
        if unread > 0 {
            Label("\(unread)", systemImage: "envelope.badge.fill").labelStyle(.titleAndIcon)
        } else {
            Image(systemName: "envelope")
        }
    }
}

struct MenuBarMenu: View {
    @EnvironmentObject var store: Store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let unread = store.unreadInboxes
        Text(unread == 0 ? String(localized: "No unread email") : String(localized: "\(unread) unread"))
        if store.accounts.count > 1 {
            ForEach(store.shownAccounts) { s in
                let n = s.box("inbox")?.unreadEmails ?? 0
                Text("\(s.account.label): \(n)")
            }
        }
        Divider()
        Button { MacBackground.showMain(openWindow) } label: { Label("Open JMAP Connect", systemImage: "macwindow") }
            .keyboardShortcut("o")
        Button {
            MacBackground.showMain(openWindow)
            NotificationCenter.default.post(name: .lanternCompose, object: nil)
        } label: { Label("New message", systemImage: "square.and.pencil") }
            .keyboardShortcut("n")
        Button { Task { await store.refresh() } } label: { Label("Check for new mail", systemImage: "arrow.clockwise") }
        Divider()
        Button { NSApp.terminate(nil) } label: { Label("Quit JMAP Connect", systemImage: "power") }
            .keyboardShortcut("q")
    }
}

/// Settings > Notifications on the Mac: keep alerts coming with the window closed.
struct MacBackgroundSettings: View {
    @AppStorage(MacBackground.menuBarKey) private var menuBar = true
    @State private var atLogin = MacBackground.opensAtLogin
    @State private var note: String?

    var body: some View {
        Section {
            Toggle(isOn: $menuBar) { Label("Show in the menu bar", systemImage: "menubar.rectangle") }
            Toggle(isOn: $atLogin) { Label("Open at login", systemImage: "power.circle") }
                .onChange(of: atLogin) { _, on in
                    guard on != MacBackground.opensAtLogin else { return }
                    note = MacBackground.setOpensAtLogin(on)
                    atLogin = MacBackground.opensAtLogin
                }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("With the window closed") } footer: {
            Text("JMAP Connect keeps listening for new mail when you close its window, so alerts arrive within seconds. Open at login starts it quietly in the menu bar when your Mac starts. Quit it from the menu bar to stop alerts.")
        }
        .onAppear { atLogin = MacBackground.opensAtLogin }
    }
}
#endif
