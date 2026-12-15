// Apple Watch (1.2): the iPhone hands its accounts to the Watch app, which then talks to the mail server itself,
// so the Watch works on its own Wi-Fi or mobile signal too. Nothing goes through any server of ours.
// WatchConnectivity is encrypted end to end between the paired iPhone and Watch.

#if os(iOS)
import Foundation
import WatchConnectivity

@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private weak var store: Store?

    func start(_ store: Store) {
        self.store = store
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        if s.delegate == nil { s.delegate = self }
        if s.activationState == .activated { send() } else { s.activate() }
        if refreshes == nil {
            refreshes = NotificationCenter.default.addObserver(forName: FastmailOAuth.refreshed, object: nil, queue: .main) { _ in
                Task { @MainActor in WatchLink.shared.send() }
            }
        }
    }
    private var refreshes: NSObjectProtocol?

    /// Makes sure every Fastmail sign in has an access token with some life left before handing them over.
    private func freshen() async {
        for s in store?.accounts ?? [] {
            if let secret = Keychain.read(s.account.id), FastmailOAuth.isOAuth(secret) {
                _ = try? await FastmailOAuth.accessToken(FastmailOAuth.keyId(secret))
            }
        }
    }

    /// The accounts as the Watch needs them. Sample mail goes across as a flag, so the Watch shows its own samples.
    private var context: [String: Any] {
        let all = store?.accounts ?? []
        let real = all.filter { $0.account.kind != Demo.kind }.compactMap { s -> [String: String]? in
            guard var token = Keychain.read(s.account.id) else { return nil }
            // A Fastmail sign in (OAuth) can't be shared with another device, so the Watch gets only the current
            // short lived access token, and a new one each time the iPhone refreshes it (or when the Watch asks).
            if FastmailOAuth.isOAuth(token) {
                guard let t = OAuthStore.read(FastmailOAuth.keyId(token)), !t.signedOut else { return nil }
                token = t.access
            }
            return ["id": s.account.id, "label": s.account.label, "session": s.account.sessionURL, "token": token]
        }
        return ["accounts": real, "sample": all.contains { $0.account.kind == Demo.kind }, "replies": QuickReplies.current,
                "theme": Theme.current.rawValue, "v": 2]
    }

    /// Whether there's a paired Watch with JMAP Connect on it (Settings shows the Apple Watch page only then).
    var watchReady: Bool {
        guard WCSession.isSupported() else { return false }
        let s = WCSession.default
        return s.activationState == .activated && s.isPaired && s.isWatchAppInstalled
    }

    /// Hands the Watch a Fastmail sign in of its own. It goes once, queued until the Watch is in reach, and the
    /// iPhone keeps no copy: Fastmail's refresh tokens work once, so only one device may hold each.
    func sendGrant(account: String, _ t: OAuthTokens) -> Bool {
        guard watchReady else { return false }
        WCSession.default.transferUserInfo(["grant": ["id": account, "access": t.access, "refresh": t.refresh,
                                                      "expires": t.expires.timeIntervalSince1970, "client": FastmailOAuth.clientId]])
        return true
    }

    /// Tells the Watch to forget its own sign in for an account.
    func forgetGrant(account: String) {
        guard watchReady else { return }
        WCSession.default.transferUserInfo(["forget": account])
    }

    func send() {
        let s = WCSession.default
        guard WCSession.isSupported(), s.activationState == .activated, s.isPaired, s.isWatchAppInstalled else { return }
        try? s.updateApplicationContext(context)
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.send() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.send() }
    }

    /// The Watch asks again when it opens with no accounts, or when Fastmail stops accepting its access token.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            await self.freshen()
            replyHandler(self.context)
        }
    }
}
#endif
