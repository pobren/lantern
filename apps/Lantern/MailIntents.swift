// Siri and Shortcuts (1.6, Paul 15 Dec 2026): "Check my inbox in JMAP Connect" says how many unread emails there
// are and who the newest are from; "Search mail in JMAP Connect" finds emails saved on the device and says what it
// found; "New email in JMAP Connect" opens a new email, with who it's to and the subject filled in when given.
// Every phrase also shows up as an action in the Shortcuts app. Reading mail needs the device unlocked, and nothing
// leaves it: the answers come from the mail already saved on this device and from your own mail server.

import AppIntents
import SwiftUI

struct CheckInboxIntent: AppIntent {
    static var title: LocalizedStringResource = "Check inbox"
    static var description: IntentDescription? = "Says how many unread emails are in your inboxes, and who the newest are from."
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let store = Store.app
        guard store.hasAccounts else {
            return .result(value: 0, dialog: IntentDialog(stringLiteral: String(localized: "Add a mail account in JMAP Connect first.")))
        }
        if store.accounts.allSatisfy({ $0.mailboxes.isEmpty }) { await store.refresh() }
        let unread = store.unreadInboxes
        let newest = store.shownAccounts.flatMap(\.inbox).filter(\.isUnread).sorted { $0.date > $1.date }
        let names = MailIntentWords.names(newest.prefix(6).map { $0.sender.display })
        let text: String
        if unread == 0 {
            text = String(localized: "Your inbox is all read.")
        } else if names.isEmpty {
            text = String(localized: "You have \(unread) unread emails.")
        } else {
            text = String(localized: "You have \(unread) unread emails. The newest are from \(names).")
        }
        return .result(value: unread, dialog: IntentDialog(stringLiteral: text))
    }
}

struct SearchMailIntent: AppIntent {
    static var title: LocalizedStringResource = "Search mail"
    static var description: IntentDescription? = "Finds emails saved on this device and says how many match, with the newest few."
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Search for", requestValueDialog: "What should I look for?")
    var words: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let store = Store.app
        let typed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            return .result(value: 0, dialog: IntentDialog(stringLiteral: String(localized: "Nothing to search for.")))
        }
        let found = await store.savedItems(words: typed, folder: .allInboxes, scope: .allMail, limit: 50)
        let text: String
        if found.isEmpty {
            text = String(localized: "No emails saved on this device match \(typed).")
        } else {
            let top = found.prefix(3).map { "\($0.email.sender.display): \($0.email.title)" }.joined(separator: ". ")
            text = String(localized: "\(found.count) emails match. The newest: \(top).")
        }
        return .result(value: found.count, dialog: IntentDialog(stringLiteral: text))
    }
}

struct OpenSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "Show search results"
    static var description: IntentDescription? = "Opens JMAP Connect with a search of all your mail."
    static var openAppWhenRun = true

    @Parameter(title: "Search for", requestValueDialog: "What should I look for?")
    var words: String

    @MainActor
    func perform() async throws -> some IntentResult {
        MailLinks.shared.search = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return .result()
    }
}

struct NewEmailIntent: AppIntent {
    static var title: LocalizedStringResource = "New email"
    static var description: IntentDescription? = "Opens a new email in JMAP Connect, with who it's to and the subject filled in if you give them."
    static var openAppWhenRun = true

    @Parameter(title: "To") var to: String?
    @Parameter(title: "Subject") var subject: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        var draft = ComposeDraft.new(store: Store.app)
        draft.to = to ?? ""
        draft.subject = subject ?? ""
        MailLinks.shared.compose = draft
        return .result()
    }
}

struct JMAPConnectShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CheckInboxIntent(),
                    phrases: ["Check my inbox in \(.applicationName)", "Check my mail in \(.applicationName)",
                              "Any new mail in \(.applicationName)"],
                    shortTitle: "Check inbox", systemImageName: "tray")
        AppShortcut(intent: SearchMailIntent(),
                    phrases: ["Search mail in \(.applicationName)", "Search emails in \(.applicationName)"],
                    shortTitle: "Search mail", systemImageName: "magnifyingglass")
        AppShortcut(intent: NewEmailIntent(),
                    phrases: ["New email in \(.applicationName)", "Write an email in \(.applicationName)"],
                    shortTitle: "New email", systemImageName: "square.and.pencil")
    }
}

enum MailIntentWords {
    /// "Maya, Sam and Priya": up to three different names, joined the way the device's language joins a list.
    static func names(_ all: [String]) -> String {
        var seen: [String] = []
        for n in all where !n.isEmpty && !seen.contains(n) { seen.append(n) }
        return ListFormatter.localizedString(byJoining: Array(seen.prefix(3)))
    }
}

/// Things asked of the main window from outside it: a new email from Siri or a mail link, a search from Shortcuts.
/// The window picks them up as soon as it's on screen, even when the request started the app.
@MainActor
final class MailLinks: ObservableObject {
    static let shared = MailLinks()
    @Published var compose: ComposeDraft?
    @Published var search: String?

    /// mailto:someone@example.com?cc=...&subject=...&body=... as a new email (RFC 6068).
    func open(_ url: URL, store: Store) -> Bool {
        guard url.scheme?.lowercased() == "mailto" else { return false }
        var draft = ComposeDraft.new(store: store)
        let raw = url.absoluteString.dropFirst("mailto:".count)
        let parts = raw.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let to = parts.first.map { String($0).removingPercentEncoding ?? String($0) } ?? ""
        var tos = to.isEmpty ? [] : [to]
        var cc: [String] = [], bcc: [String] = []
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let key = kv[0].lowercased()
                let value = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: "%20").removingPercentEncoding ?? String(kv[1])) : ""
                switch key {
                case "to": if !value.isEmpty { tos.append(value) }
                case "cc": if !value.isEmpty { cc.append(value) }
                case "bcc": if !value.isEmpty { bcc.append(value) }
                case "subject": draft.subject = value
                case "body": draft.text = value + draft.text
                default: break
                }
            }
        }
        draft.to = tos.joined(separator: ", ")
        draft.cc = cc.joined(separator: ", ")
        draft.bcc = bcc.joined(separator: ", ")
        compose = draft
        return true
    }
}
