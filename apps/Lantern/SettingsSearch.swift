import SwiftUI

/// Search for Settings (Paul, 2 Jan 2027: "as we are adding more settings, can you add a search bar").
/// Each entry names a setting as it reads on its page, the page it's on, and other words people might type.
/// Matching uses the words in your language and in English, so "badge" still finds the app icon count.
enum SettingsSearch {
    enum Page: String, CaseIterable {
        case notifications, sending, reading, security, appearance, offline, fastmail, accounts, watch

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
            case .watch: return "Apple Watch"
            }
        }
    }

    struct Entry: Identifiable, Hashable {
        let title: String
        let page: Page
        var words: [String] = []
        var id: String { page.rawValue + "/" + title }
    }

    static let entries: [Entry] = {
        var all: [Entry] = [
            Entry(title: "Tell me about new mail", page: .notifications, words: ["notifications", "alerts", "banner", "sound"]),
            Entry(title: "Unread count on the app icon", page: .notifications, words: ["badge", "unread", "icon"]),
            Entry(title: "Alert me about", page: .notifications, words: ["folders", "alerts", "notifications"]),
            Entry(title: "Only VIPs alert me", page: .notifications, words: ["vip", "important", "people"]),
            Entry(title: "Undo send", page: .sending, words: ["undo", "delay", "unsend"]),
            Entry(title: "I use labels, not folders", page: .sending, words: ["labels", "folders"]),
            Entry(title: "New emails from", page: .sending, words: ["from", "address", "identity", "alias"]),
            Entry(title: "Signature and Reply to", page: .sending, words: ["signature", "reply to", "reply-to"]),
            Entry(title: "Send large files as links", page: .sending, words: ["attachments", "big files", "storage", "bucket", "s3", "r2"]),
            Entry(title: "Email list", page: .reading, words: ["compact", "comfortable", "density", "list"]),
            Entry(title: "Group into conversations", page: .reading, words: ["threads", "conversations", "grouping"]),
            Entry(title: "Text size", page: .reading, words: ["font", "bigger", "smaller", "size"]),
            Entry(title: "Load pictures from the web", page: .security, words: ["images", "pictures", "remote", "privacy"]),
            Entry(title: "Show sender pictures", page: .reading, words: ["gravatar", "avatars", "photos", "initials"]),
            Entry(title: "Block trackers", page: .security, words: ["tracking", "pixels", "privacy", "spy"]),
            Entry(title: "Find mail in Spotlight", page: .reading, words: ["spotlight", "search", "index"]),
            Entry(title: "Newsletter manager", page: .reading, words: ["newsletters", "unsubscribe", "mailing lists"]),
            Entry(title: "Private AI", page: .reading, words: ["ai", "summarise", "summary", "apple intelligence"]),
            Entry(title: "Lock with Face ID", page: .security, words: ["lock", "face id", "touch id", "passcode", "security", "privacy"]),
            Entry(title: "Colour", page: .appearance, words: ["theme", "accent", "color", "colour"]),
            Entry(title: "Match the app icon", page: .appearance, words: ["icon", "app icon"]),
            Entry(title: "Background", page: .appearance, words: ["warm paper", "true black", "dark", "light"]),
            Entry(title: "Dark emails in dark mode", page: .appearance, words: ["dark mode", "night"]),
            Entry(title: "Keep full emails for", page: .offline, words: ["offline", "download", "storage", "space"]),
            Entry(title: "Masked Email", page: .fastmail, words: ["masked", "aliases", "private address"]),
            Entry(title: "Out of office", page: .fastmail, words: ["vacation", "away", "holiday", "auto reply", "autoreply"]),
            Entry(title: "Accounts", page: .accounts, words: ["add account", "remove", "sign out", "sign in", "password"]),
            Entry(title: "Test connection", page: .accounts, words: ["test", "connection", "server", "problem"]),
            Entry(title: "Report a problem", page: .accounts, words: ["about", "version", "build", "help", "bug", "community", "idea"])
        ]
        #if os(iOS)
        all += [
            Entry(title: "Instant alerts", page: .notifications, words: ["push", "instant", "notifications"]),
            Entry(title: "Sound when sending", page: .sending, words: ["whoosh", "sound", "sent"]),
            Entry(title: "Apple Watch", page: .watch, words: ["watch", "quick replies", "wrist"])
        ]
        #else
        all += [
            Entry(title: "Let AI apps use my email", page: .security, words: ["mcp", "claude", "cursor", "chatgpt", "ai"]),
            Entry(title: "Toolbar", page: .appearance, words: ["toolbar", "buttons", "order", "reorder"])
        ]
        #endif
        return all
    }()

    /// The settings that match what's typed, in page order.
    static func find(_ query: String, fastmail: Bool, onlyFastmail: Bool) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return [] }
        return entries.filter { e in
            guard e.page != .fastmail || fastmail else { return false }
            let words = [e.title, String(localized: String.LocalizationValue(e.title)),
                         e.page.title, String(localized: String.LocalizationValue(e.page.title))] + e.words
            return words.contains { $0.lowercased().contains(q) }
        }
    }
}
