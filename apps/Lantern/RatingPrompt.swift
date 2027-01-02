// Ask for an App Store rating (Paul, 2 Jan 2027, for 1.9), with Apple's own rating prompt.
//
// It asks at a calm moment: just after an email has gone, once the compose window has closed, and only when JMAP
// Connect has been in use for a week and has sent a few emails. Never on first launch, never while writing, never in
// sample mail, at most once per version and no more than every four months (Apple also caps it at three times a
// year and lets people turn these prompts off). Everyone is asked the same way: Apple's rules forbid asking only
// happy users or offering anything in return.

import SwiftUI
import StoreKit

@MainActor
final class RatingPrompt: ObservableObject {
    static let shared = RatingPrompt()

    @Published var askNow = false

    private let defaults = UserDefaults.standard
    private let firstSeenKey = "ratingFirstSeen"
    private let sentKey = "ratingSentCount"
    private let askedVersionKey = "ratingAskedVersion"
    private let askedAtKey = "ratingAskedAt"

    private init() {
        if defaults.object(forKey: firstSeenKey) == nil { defaults.set(Date(), forKey: firstSeenKey) }
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    /// An email has just been sent (or scheduled): maybe ask, a moment after the compose window closes.
    func noteSent(sample: Bool) {
        guard !sample else { return }
        let sent = defaults.integer(forKey: sentKey) + 1
        defaults.set(sent, forKey: sentKey)
        guard sent >= 3,
              let first = defaults.object(forKey: firstSeenKey) as? Date, Date().timeIntervalSince(first) >= 7 * 86_400,
              defaults.string(forKey: askedVersionKey) != version else { return }
        if let last = defaults.object(forKey: askedAtKey) as? Date, Date().timeIntervalSince(last) < 120 * 86_400 { return }
        defaults.set(version, forKey: askedVersionKey)
        defaults.set(Date(), forKey: askedAtKey)
        Task {
            try? await Task.sleep(for: .seconds(2))
            askNow = true
        }
    }
}

/// Shows Apple's rating prompt when RatingPrompt says it's a good moment. Goes on the main window.
struct RatingPromptHost: ViewModifier {
    @Environment(\.requestReview) private var requestReview
    @ObservedObject private var prompt = RatingPrompt.shared
    @ObservedObject private var lock = AppLockModel.shared

    func body(content: Content) -> some View {
        content.onChange(of: prompt.askNow) { _, now in
            guard now else { return }
            prompt.askNow = false
            guard !lock.locked else { return }
            requestReview()
        }
    }
}
