// Spotlight (1.6, Paul 15 Dec 2026): emails JMAP Connect has saved on this device can be found from Spotlight on the
// Mac, iPhone and iPad, by sender, subject or the first lines. Tapping one opens it in the app. The index lives on
// this device only (Apple's own Spotlight index), it's emptied for an account when the account is removed, and the
// whole of it when the setting is turned off (Settings, Reading).

import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

enum Spotlight {
    static let key = "spotlight"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static let activity = CSSearchableItemActionType

    /// Adds or refreshes these emails in Spotlight. Each is filed under its account, so removing the account
    /// removes them all.
    static func index(_ emails: [Email], account: Account) {
        guard on, !emails.isEmpty, account.kind != Demo.kind else { return }
        let items = emails.prefix(500).map { e -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: UTType.emailMessage)
            a.title = e.title
            a.subject = e.title
            a.contentDescription = e.preview
            a.authorNames = [e.sender.display]
            a.authorEmailAddresses = e.sender.email.isEmpty ? nil : [e.sender.email]
            a.recipientEmailAddresses = (e.to ?? []).map(\.email)
            a.contentCreationDate = e.date
            a.contentModificationDate = e.date
            let item = CSSearchableItem(uniqueIdentifier: account.id + "\n" + e.id, domainIdentifier: account.id, attributeSet: a)
            item.expirationDate = Date().addingTimeInterval(180 * 24 * 3600)
            return item
        }
        CSSearchableIndex.default().indexSearchableItems(Array(items)) { _ in }
    }

    /// Takes emails out of Spotlight, after they're deleted.
    static func remove(_ ids: [String], account: String) {
        guard !ids.isEmpty else { return }
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids.map { account + "\n" + $0 }) { _ in }
    }

    /// Empties Spotlight of one account's emails, or of every email when account is nil.
    static func forget(account: String? = nil) {
        if let account {
            CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [account]) { _ in }
        } else {
            CSSearchableIndex.default().deleteAllSearchableItems { _ in }
        }
    }

    /// The email a Spotlight result points at.
    static func ref(_ activity: NSUserActivity) -> MessageRef? {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        let parts = id.split(separator: "\n", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return MessageRef(account: String(parts[0]), email: String(parts[1]))
    }
}
