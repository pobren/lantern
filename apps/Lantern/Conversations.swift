// Conversations in the list (Paul, 19 Dec 2026): emails are grouped into one row per conversation, and the row now
// shows who's in it ("Julien, me") and how many emails it holds, so a reply doesn't hide inside it. Grouping can be
// turned off in Settings, Reading, for one row per email.

import Foundation

enum Conversations {
    static let key = "groupConversations"
    /// On unless turned off in Settings.
    static var grouped: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Where a row's details are kept: the newest email changes when a reply arrives, so it's counted again.
    static func key(_ item: Item) -> String { item.account.id + "/" + item.email.threadId + "/" + item.email.id }

    struct Info: Hashable {
        let count: Int
        let people: String

        init(emails: [Email], mine: Set<String>) {
            count = emails.count
            var seen = Set<String>(), names: [String] = []
            for e in emails.sorted(by: { $0.date < $1.date }) {
                let address = e.sender.email.lowercased()
                guard !address.isEmpty, seen.insert(address).inserted else { continue }
                names.append(mine.contains(address) ? String(localized: "me") : Self.short(e.sender))
            }
            // Your own name last, the way Gmail and Fastmail show it.
            if let i = names.firstIndex(of: String(localized: "me")), names.count > 1 { names.append(names.remove(at: i)) }
            people = names.count > 3 ? names.prefix(2).joined(separator: ", ") + " … " + names.last! : names.joined(separator: ", ")
        }

        /// A first name for a person, or the part of the address before the @.
        static func short(_ a: EmailAddress) -> String {
            if let name = a.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                return name.split(separator: " ").first.map(String.init) ?? name
            }
            return a.email.split(separator: "@").first.map(String.init) ?? a.email
        }
    }
}
