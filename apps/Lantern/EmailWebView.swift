// Shows an email the way its sender laid it out, safely: no scripts, nothing it can submit, links open in your
// browser, and pictures from the web load only when you allow them (Settings, or the button on the email).

import SwiftUI
import WebKit

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

struct EmailWebView: PlatformViewRepresentable {
    let html: String
    let remoteImages: Bool
    /// Dark mode for emails (Settings, Appearance): drawn dark, unless the person chose Show as sent.
    var dark = false
    /// Told how far down the email has been scrolled (iPhone and iPad), so the header can fold away.
    var onScroll: ((CGFloat) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    private func makeView(_ context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()          // no cookies kept between emails
        #if os(iOS)
        // Dates, times, addresses and numbers are underlined, and a tap offers Add to Calendar, Maps or Call, as in Apple Mail.
        config.dataDetectorTypes = [.calendarEvent, .phoneNumber, .address, .link, .flightNumber, .trackingNumber]
        #endif
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.delegate = context.coordinator
        // Drawn under the bottom buttons (ReadingPane): scroll insets follow the safe area, so the end of the email
        // can still be scrolled clear of them.
        view.scrollView.contentInsetAdjustmentBehavior = .always
        context.coordinator.onScroll = onScroll
        #endif
        return view
    }

    private func show(_ view: WKWebView, _ context: Context) {
        let page = Self.wrap(html, remoteImages: remoteImages, dark: dark)
        guard context.coordinator.loaded != page else { return }
        context.coordinator.loaded = page
        view.loadHTMLString(page, baseURL: nil)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> WKWebView { makeView(context) }
    func updateNSView(_ view: WKWebView, context: Context) { show(view, context) }
    #else
    func makeUIView(context: Context) -> WKWebView { makeView(context) }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onScroll = onScroll
        show(view, context)
    }
    #endif

    /// Wraps the email in a page with a strict content policy: inline styles and data: pictures always,
    /// web pictures, styles and fonts only when allowed, and never scripts, frames, forms or plugins.
    /// Emails are drawn on white, as their senders designed them, unless dark emails are on and the device is dark.
    /// Plain text as email HTML, for when only the text could be fetched.
    static func plain(_ text: String) -> String {
        let safe = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return "<div class=\"lantern-text\" dir=\"auto\">" + safe + "</div>"
    }

    static func wrap(_ html: String, remoteImages: Bool, dark: Bool = false) -> String {
        let web = remoteImages ? " https: http:" : ""
        let policy = "default-src 'none'; img-src data:\(web); style-src 'unsafe-inline'\(web); font-src data:\(web); media-src data:\(web); form-action 'none'; frame-src 'none'; script-src 'none'"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="\(dark ? "dark" : "light only")">
        <style>
          html { -webkit-text-size-adjust: 100%; background: #fff; }
          body { margin: 0 !important; padding: 18px 12px 48px !important; background: #fff; font: \(Int((CGFloat(Look.bodyPoints) * Look.textFactor).rounded()))px/1.55 -apple-system, BlinkMacSystemFont, sans-serif; color: #16191D; word-wrap: break-word; overflow-wrap: anywhere; }
          img { max-width: 100%; }
          /* height:auto only where a width is also given. Emails that size a picture by height alone (Apple's
             invitation icons) would otherwise draw at full size on top of their buttons. */
          img[width] { height: auto; }
          html:not(.jc-fit) table { max-width: 100% !important; }
          /* Apple's iCalendar invitations push each button's icon 100 points right on phone screens
             (.icon-margin-left in their own @media rule), so the buttons look off centre. Straighten them. */
          .button .icon-margin-left { margin-left: 0 !important; }
          .lantern-text { white-space: pre-wrap; }
          a { color: #\(Theme.current.hex); }
          blockquote { margin: 0; margin-inline-start: 10px; padding-inline-start: 12px; border-inline-start: 3px solid #E3E6EB; color: #5B6570; }
        </style>\(dark ? DarkEmails.css : "")</head><body>\(html)</body></html>
        """
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?
        var onScroll: ((CGFloat) -> Void)?

        /// Emails laid out wider than the screen (Apple's invitations are 680 points) are shown whole and shrunk to
        /// fit, as Apple Mail does. Squeezing only their tables left fixed width parts behind, so buttons drew off centre.
        /// Runs in the app's own script world: the email's scripts stay switched off.
        static let fitScript = """
        const d = document.documentElement;
        const w = window.innerWidth;
        d.classList.add('jc-fit');
        const full = d.scrollWidth;
        if (w > 0 && full > w + 2) { document.body.style.zoom = String(w / full); }
        else { d.classList.remove('jc-fit'); }
        """

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.callAsyncJavaScript(Self.fitScript, arguments: [:], in: nil, in: .defaultClient, completionHandler: nil)
        }

        /// Only our own page loads in place. A link the reader clicks opens in their browser,
        /// and anything else the email tries (a redirect, a form) is stopped.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let url = action.request.url
            if action.navigationType == .linkActivated, let url {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    #if os(macOS)
                    NSWorkspace.shared.open(url)
                    #else
                    await UIApplication.shared.open(url)
                    #endif
                }
                return .cancel
            }
            return (url == nil || url?.scheme == "about") ? .allow : .cancel
        }
    }
}

#if os(iOS)
extension EmailWebView.Coordinator: UIScrollViewDelegate {
    /// Only the reader's own scrolling counts, not the jump when a new email loads.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating else { return }
        onScroll?(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
    }
}
#endif
