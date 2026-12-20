// Sign in codes in one click (1.8, community #60): an email that carries a one time code ("Your code is 482913")
// gets a Copy code button above it, so there's no picking six digits out of the email and typing them.

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum SignInCode {
    /// Words that say an email carries a code. Checked in the subject and the start of the email.
    private static let hints = ["code", "passcode", "one-time", "one time", "verification", "verify", "otp", "2fa",
                                "two-factor", "two factor", "sign in", "sign-in", "log in", "login", "security", "pin",
                                "confirm", "authentication"]

    /// The code in an email, or nil. Looks for 4 to 8 digits (or 6 to 8 letters and digits with at least two digits)
    /// close to a word like "code", so order numbers and phone numbers far away from such words are left alone.
    static func find(subject: String, text: String) -> String? {
        let start = String(text.prefix(3000))
        let all = (subject + "\n" + start)
        let lower = all.lowercased()
        guard hints.contains(where: { lower.contains($0) }) else { return nil }
        let patterns = [#"(?<![\w\-/.:#£$€])(\d{4,8}|\d{3}[ -]\d{3})(?![\w\-/:%]|\.\d)"#,
                        #"(?<![\w\-])(?=[A-Z0-9]{6,8}\b)(?=(?:[A-Z]*\d){2})(?=(?:\d*[A-Z]){1})[A-Z0-9]{6,8}(?![\w\-])"#]
        let ns = all as NSString
        var best: (code: String, distance: Int)?
        for (n, p) in patterns.enumerated() {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: all, range: NSRange(location: 0, length: ns.length)) {
                let code = ns.substring(with: m.range)
                let digits = code.filter(\.isNumber)
                // Years and times of day aren't codes.
                if n == 0, digits.count == 4, let y = Int(digits), (1900...2100).contains(y) { continue }
                guard let d = distanceToHint(lower as NSString, at: m.range), d < 120 else { continue }
                if best == nil || d < best!.distance { best = (code.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: ""), d) }
            }
            if best != nil { break }
        }
        return best?.code
    }

    private static func distanceToHint(_ lower: NSString, at range: NSRange) -> Int? {
        var nearest: Int?
        for h in ["code", "passcode", "otp", "pin", "verification", "one-time", "one time", "sign in", "log in", "login"] {
            var search = NSRange(location: 0, length: lower.length)
            while true {
                let r = lower.range(of: h, options: [], range: search)
                guard r.location != NSNotFound else { break }
                let d = r.location < range.location ? range.location - (r.location + r.length) : r.location - (range.location + range.length)
                nearest = min(nearest ?? .max, max(d, 0))
                search = NSRange(location: r.location + r.length, length: lower.length - r.location - r.length)
            }
        }
        return nearest
    }

    static func copy(_ code: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        #else
        UIPasteboard.general.string = code
        #endif
    }
}

/// The bar above an email that carries a sign in code.
struct SignInCodeBar: View {
    let code: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill").foregroundStyle(Look.accent)
            Text("Sign in code").font(.callout).foregroundStyle(.secondary)
            Text(code).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                SignInCode.copy(code)
                copied = true
                Task { try? await Task.sleep(for: .seconds(2)); copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .accessibilityIdentifier("copy-sign-in-code")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Look.accent.opacity(0.08)))
    }
}
