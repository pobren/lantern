// JMAP Connect: a clean, fast, native mail app for Fastmail, built on JMAP. One app for Mac, iPhone and iPad.

import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

@main
struct LanternApp: App {
    @StateObject private var store = Store.app
    #if os(macOS)
    @NSApplicationDelegateAdaptor(ScreenshotAppDelegate.self) private var screenshots
    @AppStorage(MacBackground.menuBarKey) private var menuBar = true
    #else
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var push
    #endif
    @Environment(\.scenePhase) private var phase
    /// The colour theme (Settings, Appearance): every window takes its tint from it, and changes at once.
    @AppStorage(Theme.key) private var theme = Theme.blue
    @AppStorage(Paper.key) private var paper = Paper.system
    static let refreshTask = "dev.paulobrien.lantern.refresh"

    init() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        #if os(macOS)
        MCPServer.shared.startIfOn(Store.app)
        #endif
        #if os(iOS)
        AlertActions.register()
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup(id: MacBackground.mainWindow) {
            window.frame(minWidth: 900, minHeight: 580)
        }
        // The window can't be made smaller than its contents. Without this, a smaller window cut the contents off at
        // the top and bottom: the first emails and folders sat under the toolbar and the lists wouldn't scroll to
        // them (Paul, 17 Dec 2026).
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New message") { NotificationCenter.default.post(name: .lanternCompose, object: nil) }
                    .keyboardShortcut("n")
            }
            CommandMenu("Mailbox") {
                Button("Contacts") { NotificationCenter.default.post(name: .lanternContacts, object: nil) }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Divider()
                Button("Check for new mail") { Task { await store.refresh() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift, .option])
            }
            MessageCommands()
            HelpCommands()
        }

        WindowGroup("Email", for: MessageRef.self) { $ref in
            if let ref {
                MessageWindow(ref: ref)
                    .appLock()
                    .environmentObject(store)
                    .tint(theme.colour)
                    .frame(minWidth: 520, minHeight: 420)
            }
        }
        .defaultSize(width: 760, height: 820)

        // Every new email, reply and forward opens in a window of its own (see ComposeWindows).
        compose
        .defaultSize(width: 720, height: 640)

        Settings {
            SettingsView().environmentObject(store).tint(theme.colour)
        }

        // Help > Keyboard shortcuts (see KeyboardShortcuts.swift).
        Window("Keyboard shortcuts", id: "shortcuts") {
            KeyboardShortcutsView().tint(theme.colour)
        }
        .windowResizability(.contentSize)

        // The envelope in the menu bar: alerts keep coming with every window closed (see MacBackground).
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarMenu().environmentObject(store)
        } label: {
            MenuBarLabel().environmentObject(store)
        }
        #else
        WindowGroup {
            window
        }
        .onChange(of: phase) { _, now in
            if now == .background {
                Self.scheduleRefresh()
                UndoSend.shared.flushInBackground()
            }
            if now == .active {
                Task { await InstantAlerts.shared.sync(store) }
                WatchLink.shared.start(store)
            }
        }
        // The background mail check is registered in PushAppDelegate (MailRefresh), not with SwiftUI's
        // .backgroundTask: that finished the task off the main thread, and UIKit then aborted while updating the
        // app's snapshot if the app was being opened at the same moment (TestFlight 279 crash, 30 Nov).

        // iPad: an email moved out of its sheet into a window of its own (Open in new window).
        compose
        #endif
    }

    #if os(iOS)
    /// Asks iOS to wake Lantern to check for mail in about 15 minutes. iOS decides the real time.
    static func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
    #endif

    private var compose: some Scene {
        WindowGroup("New message", for: UUID.self) { $id in
            if let id {
                ComposeWindow(id: id)
                    .appLock()
                    .environmentObject(store)
                    .tint(theme.colour)
            }
        }
    }

    private var window: some View {
        RootView()
            // Lock with Face ID (Settings, Reading): covers the mail until Face ID, Touch ID or the passcode.
            .appLock()
            .environmentObject(store)
            .tint(theme.colour)
            #if os(macOS)
            // The highlight on the chosen folder and email takes the theme too (the older accentColor still reaches it).
            .accentColor(theme.colour)
            #endif
            // Look.accent, Look.paper and Look.ground are read when drawn, so redraw every view that watches the store
            // when the colour or background changes (Paul, 17 Dec 2026: picking a colour on the Mac changed nothing).
            .onChange(of: theme) { _, _ in store.objectWillChange.send() }
            .onChange(of: paper) { _, _ in store.objectWillChange.send() }
            .task { await Notifier.ask() }
            // Large file links past the date you chose are deleted from your storage (LargeFiles.swift).
            .task { LargeFiles.watchNetwork(); await LargeFiles.removeExpired() }
    }
}

extension Notification.Name {
    static let lanternCompose = Notification.Name("lanternCompose")
    static let lanternContacts = Notification.Name("lanternContacts")
}
