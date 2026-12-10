// New mail notifications and the unread badge.
// On Mac, Lantern hears about new mail the moment it arrives (JMAP push) while it's open. On iPhone and iPad it
// also checks in the background when iOS lets it, usually every 15 minutes or so; with instant alerts switched on,
// Fastmail's notices come through our relay (see InstantAlerts.swift).

import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
enum Notifier {
    static let enabledKey = "notifications"
    static let badgeKey = "badge"

    private static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    private static var showBadge: Bool { UserDefaults.standard.object(forKey: badgeKey) as? Bool ?? true }

    static func ask() async {
        guard enabled, !Demo.launchedForScreens else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// Tells you about unread emails that arrived since the last check. The very first check only sets the mark,
    /// so adding an account doesn't set off a flood of old mail.
    static func newMail(in inbox: [Email], account: Account) {
        let key = "notified-" + account.id
        let newest = inbox.map(\.date).max() ?? Date()
        guard let last = UserDefaults.standard.object(forKey: key) as? Date else {
            UserDefaults.standard.set(newest, forKey: key)
            return
        }
        let arrived = inbox.filter { $0.isUnread && $0.date > last }.sorted { $0.date < $1.date }
        guard !arrived.isEmpty else { return }
        UserDefaults.standard.set(max(newest, last), forKey: key)
        guard enabled else { return }
        // VIP only alerts, or a paused inbox: only VIPs set off an alert (see VIP.swift).
        let fresh = arrived.filter { Quiet.shared.alerts(from: $0.sender.email) }
        guard !fresh.isEmpty else { return }
        #if os(iOS)
        // Instant alerts already tell you about each email for this account, even once you've tapped the alert
        // and it's gone from the lock screen. Telling you again from here would show the same email twice.
        if UserDefaults.standard.bool(forKey: InstantAlerts.enabledKey),
           PushRecords.all().contains(where: { $0.accountId == account.id && $0.live }) { return }
        #endif

        let center = UNUserNotificationCenter.current()
        if fresh.count > 4 {
            let content = UNMutableNotificationContent()
            content.title = "\(fresh.count) new emails"
            content.body = fresh.suffix(3).reversed().map { "\($0.sender.display): \($0.title)" }.joined(separator: "\n")
            content.sound = .default
            content.threadIdentifier = account.id
            center.add(UNNotificationRequest(identifier: "batch-\(account.id)-\(Int(newest.timeIntervalSince1970))", content: content, trigger: nil))
            return
        }
        // Instant alerts may already have shown some of these: skip any already on screen.
        Task {
            let shown = Set(await center.deliveredNotifications().compactMap { $0.request.content.userInfo["email"] as? String })
            for e in fresh where !shown.contains(e.id) {
                post(e, account: account, center: center)
            }
        }
    }

    private static func post(_ e: Email, account: Account, center: UNUserNotificationCenter) {
        let content = UNMutableNotificationContent()
        content.title = e.sender.display
        content.subtitle = e.title
        content.body = e.preview ?? ""
        content.sound = .default
        content.threadIdentifier = account.id + "/" + e.threadId
        content.userInfo = ["account": account.id, "email": e.id]
        content.summaryArgument = account.label
        #if os(iOS)
        content.categoryIdentifier = AlertActions.category
        #endif
        center.add(UNNotificationRequest(identifier: account.id + "/" + e.id, content: content, trigger: nil))
    }

    /// The unread count on the app icon (Dock on Mac, home screen on iPhone and iPad).
    static func badge(_ unread: Int) {
        let n = showBadge ? unread : 0
        #if os(macOS)
        NSApp?.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        #else
        UNUserNotificationCenter.current().setBadgeCount(n) { _ in }
        #endif
    }
}

/// Which folders tell you about new mail, for each account (community idea 26, Michael: Fastmail rules file mail
/// away and every folder was alerting). Nothing saved means the Inbox only. Saved as mailbox ids; the instant alerts
/// extension gets a copy in each account's PushRecord.
@MainActor
enum AlertFolders {
    private static func key(_ account: String) -> String { "alertFolders-" + account }

    /// The chosen folders, or nil for the Inbox only.
    static func chosen(_ account: String) -> [String]? { UserDefaults.standard.stringArray(forKey: key(account)) }

    /// Saves the choice. Just the Inbox is saved as nothing, so it stays the default.
    static func set(_ ids: [String]?, account: String, inbox: String?) {
        if let ids, ids != [inbox].compactMap({ $0 }) {
            UserDefaults.standard.set(ids, forKey: key(account))
        } else {
            UserDefaults.standard.removeObject(forKey: key(account))
        }
        #if os(iOS)
        if var r = PushRecords.read(account), r.folders != chosen(account) {
            r.folders = chosen(account)
            PushRecords.save(r)
        }
        #endif
    }

    /// Folders it makes no sense to be told about: your own mail, and mail on its way out.
    static func offered(_ tree: [FolderEntry]) -> [FolderEntry] {
        tree.filter { !["drafts", "sent", "trash", "junk", "scheduled"].contains($0.box.role ?? "") }
    }
}

/// Shows notifications even while Lantern is open.
// Main actor on purpose: iOS calls the completion handler behind these async methods on whatever thread the
// method finishes on, and UIKit aborts (updating the app's snapshot) if that isn't the main thread. Tapping an
// alert to open the app crashed TestFlight 279 and 282 this way.
@MainActor
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// A tap opens that email; Archive and Mark as read (on instant alerts) work without opening the app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let account = info["account"] as? String, let email = info["email"] as? String else { return }
        #if os(iOS)
        if response.actionIdentifier == AlertActions.reply, let typed = response as? UNTextInputNotificationResponse {
            if let problem = await AlertActions.send(reply: typed.userText, account: account, email: email) {
                // It didn't go: say so, and keep what they wrote so it isn't lost.
                let c = UNMutableNotificationContent()
                c.title = String(localized: "Your reply didn't send")
                c.body = problem + "\n\n" + typed.userText
                c.userInfo = ["account": account, "email": email]
                try? await center.add(UNNotificationRequest(identifier: "reply-failed-" + email, content: c, trigger: nil))
            }
            return
        }
        if response.actionIdentifier == AlertActions.archive || response.actionIdentifier == AlertActions.read {
            await AlertActions.run(response.actionIdentifier, account: account, email: email)
            return
        }
        #endif
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        AlertRouter.shared.pending = MessageRef(account: account, email: email)
    }
}

/// The email a tapped alert asked to open, for the main window to pick up (even if the app was closed).
@MainActor
final class AlertRouter: ObservableObject {
    static let shared = AlertRouter()
    @Published var pending: MessageRef?
}
