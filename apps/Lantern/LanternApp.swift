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
    #else
    @UIApplicationDelegateAdaptor(RefreshAppDelegate.self) private var refresher
    #endif
    @Environment(\.scenePhase) private var phase
    static let refreshTask = "dev.paulobrien.lantern.refresh"

    init() {
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            window.frame(minWidth: 900, minHeight: 580)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New message") { NotificationCenter.default.post(name: .lanternCompose, object: nil) }
                    .keyboardShortcut("n")
            }
            CommandMenu("Mailbox") {
                Button("Check for new mail") { Task { await store.refresh() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift, .option])
            }
            MessageCommands()
            HelpCommands()
        }

        WindowGroup("Email", for: MessageRef.self) { $ref in
            if let ref {
                MessageWindow(ref: ref)
                    .environmentObject(store)
                    .tint(Look.accent)
                    .frame(minWidth: 520, minHeight: 420)
            }
        }
        .defaultSize(width: 760, height: 820)

        Settings {
            SettingsView().environmentObject(store)
        }
        #else
        WindowGroup {
            window
        }
        .onChange(of: phase) { _, now in
            if now == .background { Self.scheduleRefresh() }
        }
        // The background mail check is registered in RefreshAppDelegate (MailRefresh), not with SwiftUI's
        // .backgroundTask: that finished the task off the main thread, and UIKit then aborted while updating the
        // app's snapshot if the app was being opened at the same moment (TestFlight 279 crash, 30 Nov).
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

    private var window: some View {
        RootView()
            .environmentObject(store)
            .tint(Look.accent)
            .task { await Notifier.ask() }
    }
}

extension Notification.Name {
    static let lanternCompose = Notification.Name("lanternCompose")
}

#if os(iOS)
/// Registers the background mail check as the app starts.
final class RefreshAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MailRefresh.register()
        return true
    }
}

/// The background mail check iOS runs now and then. Everything here, including telling iOS the check is done,
/// happens on the main thread: UIKit updates the app's snapshot when a check ends and aborts if that is off it.
@MainActor
final class MailRefresh {
    private let task: BGTask
    private var work: Task<Void, Never>?
    private var finished = false

    private init(_ task: BGTask) { self.task = task }

    nonisolated static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: LanternApp.refreshTask, using: .main) { task in
            MainActor.assumeIsolated { MailRefresh(task).start() }
        }
    }

    private func start() {
        LanternApp.scheduleRefresh()
        task.expirationHandler = { [self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(false) } }
        }
        work = Task { @MainActor in
            await Store.app.backgroundCheck()
            finish(true)
        }
    }

    private func finish(_ ok: Bool) {
        guard !finished else { return }
        finished = true
        if !ok { work?.cancel() }
        task.setTaskCompleted(success: ok)
    }
}
#endif
