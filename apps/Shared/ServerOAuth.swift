// Sign in with Thundermail, Mailbux, Faivelo and other Stalwart servers (Paul, 8 Dec 2026, for 1.4).
//
// Stalwart, which Thundermail, Mailbux and Faivelo run on, has its own app sign in: OAuth 2.0 with PKCE for apps that
// don't register first, published at /.well-known/oauth-authorization-server on the mail server. It offers the same
// mail, contacts and calendars scopes as Fastmail. Checked 8 Dec 2026:
//   Thundermail  issuer https://mail.thundermail.com, sign in page mail.thundermail.com/login
//   Mailbux      issuer https://api.mailbux.com, sign in page my.mailbux.com/login
//   Faivelo      issuer https://mx.faivelo.com, sign in page mx.faivelo.com/login
// Each showed its sign in page for our client id (the jmapconnect.app metadata address) and redirect address.
//
// The tokens are kept exactly like a Fastmail sign in (OAuthStore, "oauth:<key id>" as the account's secret), with the
// server's details alongside (OAuthTokens.server), so FastmailOAuth.header and the refresh lock work for both.
// Unlike Fastmail there's no revoke address and no resource parameter, and the refresh token is often reused.

import Foundation
import CryptoKit

/// A JMAP server's own OAuth sign in, found from its metadata.
struct OAuthServer: Codable, Equatable {
    var issuer: String
    var authorize: URL
    var token: URL
    var clientId: String
    var scopes: [String]
}

enum ServerOAuth {
    /// One redirect address for every server that isn't Fastmail (listed in jmapconnect.app/oauth/client.json too).
    static let redirectURI = "app.jmapconnect:/oauth/jmap"
    static let callbackPath = "/oauth/jmap"

    static let wanted = [
        "urn:ietf:params:oauth:scope:mail",
        "urn:ietf:params:oauth:scope:contacts",
        "urn:ietf:params:oauth:scope:calendars",
        "offline_access",
    ]

    enum Failure: LocalizedError {
        case none, refused(String)
        var errorDescription: String? {
            switch self {
            case .none: return String(localized: "This server doesn't offer a browser sign in. Use your email address and an app password instead.")
            case .refused(let why): return String(localized: "The server didn't sign you in (\(why)). Try again, or use an app password instead.")
            }
        }
    }

    /// Looks for a sign in on the server behind any of these session addresses, in order. Gives the sign in and the
    /// session addresses on that same server (the tokens only ever go there). Nil when none offers one.
    static func discover(sessions: [String]) async -> (server: OAuthServer, sessions: [String])? {
        var tried: Set<String> = []
        for session in sessions {
            guard let url = URL(string: session), url.scheme == "https", let host = url.host, tried.insert(host).inserted else { continue }
            var c = URLComponents()
            c.scheme = "https"; c.host = host; c.port = url.port
            c.path = "/.well-known/oauth-authorization-server"
            guard let meta = c.url else { continue }
            var r = URLRequest(url: meta)
            r.timeoutInterval = 15
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await URLSession.shared.data(for: r),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let issuer = json["issuer"] as? String,
                  let authorize = (json["authorization_endpoint"] as? String).flatMap(URL.init(string:)), authorize.scheme == "https",
                  let token = (json["token_endpoint"] as? String).flatMap(URL.init(string:)), token.scheme == "https"
            else { continue }
            // Only servers that take apps with no secret, with PKCE, the way we sign in.
            let methods = json["token_endpoint_auth_methods_supported"] as? [String] ?? ["none"]
            let pkce = json["code_challenge_methods_supported"] as? [String] ?? []
            guard methods.contains("none"), pkce.contains("S256") else { continue }
            let offered = json["scopes_supported"] as? [String]
            let scopes = offered.map { o in wanted.filter(o.contains) } ?? wanted
            guard scopes.contains("urn:ietf:params:oauth:scope:mail") || offered == nil else { continue }
            let server = OAuthServer(issuer: issuer, authorize: authorize, token: token, clientId: FastmailOAuth.clientId, scopes: scopes)
            return (server, sessions.filter { URL(string: $0)?.host == host })
        }
        return nil
    }

    static func start(_ server: OAuthServer, hint: String = "") -> FastmailOAuth.Request {
        let verifier = FastmailOAuth.random(48)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = FastmailOAuth.random(24)
        var c = URLComponents(url: server.authorize, resolvingAgainstBaseURL: false)!
        var items = c.queryItems ?? []
        items += [
            .init(name: "client_id", value: server.clientId),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: server.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
        ]
        if hint.contains("@") { items.append(.init(name: "login_hint", value: hint)) }
        c.queryItems = items
        return FastmailOAuth.Request(url: c.url!, state: state, verifier: verifier)
    }

    /// Checks what came back, swaps the code for tokens and keeps them. Returns the account's secret ("oauth:<key id>").
    static func finish(_ callback: URL, request: FastmailOAuth.Request, server: OAuthServer) async throws -> String {
        guard callback.scheme == FastmailOAuth.callbackScheme, callback.path == callbackPath else { throw FastmailOAuth.Failure.mixUp }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == request.state else { throw FastmailOAuth.Failure.mixUp }
        if let iss = value("iss"), iss != server.issuer { throw FastmailOAuth.Failure.mixUp }
        if let error = value("error") { throw error == "access_denied" ? FastmailOAuth.Failure.cancelled : Failure.refused(error) }
        guard let code = value("code") else { throw FastmailOAuth.Failure.mixUp }
        var tokens: OAuthTokens
        do {
            tokens = try await FastmailOAuth.post([
                "client_id": server.clientId, "redirect_uri": redirectURI, "grant_type": "authorization_code",
                "code": code, "code_verifier": request.verifier,
            ], to: server.token)
        } catch FastmailOAuth.Failure.refused(let why) {
            throw Failure.refused(why)
        } catch FastmailOAuth.TokenError.grant(_, let description) {
            throw Failure.refused(description ?? "invalid_grant")
        }
        tokens.server = server
        let key = UUID().uuidString
        OAuthStore.save(key, tokens)
        return FastmailOAuth.prefix + key
    }
}

