// Show headers (Faisal on the community, 12 Dec 2026: "I often need to see the email headers"). The email's original
// file comes from the server, the same one Save as uses, so it works on every JMAP server. The sheet shows the
// SPF, DKIM and DMARC results at the top, then every header as it arrived, and the whole source on its own tab.

import SwiftUI

/// The headers of one email, read from its original file.
struct RawHeaders {
    struct Field: Identifiable, Hashable {
        let id: Int
        let name: String
        let value: String
    }

    /// One SPF, DKIM or DMARC result from Authentication-Results, such as ("DKIM", "pass").
    struct Check: Identifiable, Hashable {
        let name: String
        let result: String
        var id: String { name }
        var passed: Bool { result == "pass" }
        var failed: Bool { ["fail", "softfail", "permerror", "temperror"].contains(result) }
    }

    let fields: [Field]
    /// The whole email as text, headers and body.
    let source: String
    /// Just the header block, as it arrived (folded lines kept), for Copy all.
    let headerText: String

    init(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        source = text
        // Headers end at the first empty line.
        let normalised = text.replacingOccurrences(of: "\r\n", with: "\n")
        let block = normalised.components(separatedBy: "\n\n").first ?? normalised
        headerText = block
        var out: [Field] = []
        var name = "", value = ""
        func finish() {
            if !name.isEmpty { out.append(Field(id: out.count, name: name, value: value.trimmingCharacters(in: .whitespaces))) }
            name = ""; value = ""
        }
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.first == " " || line.first == "\t" {
                // A folded line carries on the header above it.
                value += " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                finish()
                name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                value = String(line[line.index(after: colon)...])
            }
        }
        finish()
        fields = out
    }

    func values(_ header: String) -> [String] {
        fields.filter { $0.name.caseInsensitiveCompare(header) == .orderedSame }.map(\.value)
    }

    /// SPF, DKIM and DMARC as the receiving server saw them. The top Authentication-Results header is the one your
    /// own provider added; ones further down may have been added (or faked) before it arrived.
    var checks: [Check] {
        guard let results = values("Authentication-Results").first ?? values("ARC-Authentication-Results").first else { return [] }
        let lower = results.lowercased()
        var out: [Check] = []
        for (key, label) in [("spf", "SPF"), ("dkim", "DKIM"), ("dmarc", "DMARC")] {
            guard let r = lower.range(of: key + "=") else { continue }
            let word = lower[r.upperBound...].prefix { $0.isLetter }
            if !word.isEmpty { out.append(Check(name: label, result: String(word))) }
        }
        return out
    }

    /// The address it was sent from, as the receiving server recorded it (Return-Path), else the From address.
    var sentBy: String? {
        for v in values("Return-Path") + values("From") {
            if let lt = v.lastIndex(of: "<"), let gt = v.lastIndex(of: ">"), lt < gt {
                let a = String(v[v.index(after: lt)..<gt]).trimmingCharacters(in: .whitespaces)
                if a.contains("@") { return a }
            } else if v.contains("@") { return v.trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// The first real mail server on the way: the oldest Received header whose "from" names a host such as
    /// mail.example.com. Hops inside the sender's own provider often say only "userid" or "localhost", so those
    /// are skipped (Paul, 13 Dec 2026).
    var sendingServer: String? {
        for r in values("Received").reversed() {
            let parts = r.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let i = parts.firstIndex(where: { $0.lowercased() == "from" }), i + 1 < parts.count else { continue }
            var host = String(parts[i + 1])
            // Prefer the checked name in brackets: from helo (mail.example.com [1.2.3.4]).
            if i + 2 < parts.count, parts[i + 2].hasPrefix("(") {
                let checked = parts[i + 2].trimmingCharacters(in: CharacterSet(charactersIn: "()[]"))
                if checked.contains("."), !checked.allSatisfy({ $0.isNumber || $0 == "." }) { host = checked }
            }
            if host.contains("."), host.lowercased() != "localhost", !host.hasPrefix("[") { return host }
        }
        return nil
    }

    /// How long the email took from being sent (its Date) to reaching your provider (the newest Received).
    var transit: TimeInterval? {
        guard let sent = values("Date").first.flatMap(Self.date),
              let newest = values("Received").first, let semi = newest.lastIndex(of: ";"),
              let arrived = Self.date(String(newest[newest.index(after: semi)...])) else { return nil }
        let t = arrived.timeIntervalSince(sent)
        return t >= 0 && t < 60 * 60 * 24 * 30 ? t : nil
    }

    static func date(_ text: String) -> Date? {
        // Drop comments such as (UTC) and the day name, then try the usual email date shapes.
        var t = text.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let comma = t.firstIndex(of: ","), t.distance(from: t.startIndex, to: comma) <= 4 {
            t = String(t[t.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        }
        t = t.replacingOccurrences(of: "  +", with: " ", options: .regularExpression)
        for shape in ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z"] {
            if let d = formatter(shape).date(from: t) { return d }
        }
        return nil
    }

    private static func formatter(_ shape: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = shape
        return f
    }

    static func took(_ t: TimeInterval) -> String {
        if t < 1 { return String(localized: "under a second") }
        let f = DateComponentsFormatter()
        f.unitsStyle = .full
        f.maximumUnitCount = 2
        f.allowedUnits = t < 60 ? [.second] : t < 3600 ? [.minute, .second] : [.day, .hour, .minute]
        return f.string(from: t) ?? ""
    }
}

/// The Show headers sheet.
struct HeadersSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let email: Email
    let account: Account

    enum Tab: Hashable { case headers, source }
    @State private var tab = Tab.headers
    @State private var headers: RawHeaders?
    @State private var loading = true
    @State private var find = ""
    @State private var copied = false

    /// The text with each match of the Find box marked in yellow and bold, so it stands out in a long header.
    static func marked(_ text: String, _ words: [String]) -> Text {
        var a = AttributedString(text)
        for w in words {
            var range = a.startIndex..<a.endIndex
            while let found = a[range].range(of: w, options: .caseInsensitive) {
                a[found].inlinePresentationIntent = .stronglyEmphasized
                a[found].backgroundColor = Color.yellow.opacity(0.45)
                range = found.upperBound..<a.endIndex
            }
        }
        return Text(a)
    }

    private var findWords: [String] {
        let f = find.trimmingCharacters(in: .whitespaces)
        return f.isEmpty ? [] : [f]
    }

    private var shownFields: [RawHeaders.Field] {
        guard let headers else { return [] }
        let f = find.trimmingCharacters(in: .whitespaces)
        if f.isEmpty { return headers.fields }
        return headers.fields.filter { $0.name.localizedCaseInsensitiveContains(f) || $0.value.localizedCaseInsensitiveContains(f) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let headers {
                    VStack(spacing: 0) {
                        Picker("Show", selection: $tab) {
                            Text("Headers").tag(Tab.headers)
                            Text("Full source").tag(Tab.source)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        if tab == .headers { headerList(headers) } else { sourceView(headers) }
                    }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.secondary)
                        Text("Couldn't get this email's headers from the server.").foregroundStyle(.secondary)
                        Button { Task { await load() } } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Headers")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "xmark") }
                }
                if let headers {
                    ToolbarItem(placement: .primaryAction) {
                        let title: LocalizedStringKey = copied ? "Copied" : tab == .headers ? "Copy headers" : "Copy source"
                        Button { copy(tab == .headers ? headers.headerText : headers.source) } label: {
                            Label(title, systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .help(tab == .headers ? "Copy every header" : "Copy the whole email source")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: tab == .headers ? headers.headerText : headers.source) {
                            Label("Share…", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 760, minHeight: 480, idealHeight: 640)
        #endif
        .task { await load() }
    }

    private func load() async {
        loading = true
        headers = await store.original(email, account: account, quietly: true).map(RawHeaders.init)
        loading = false
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
    }

    @ViewBuilder private func headerList(_ h: RawHeaders) -> some View {
        List {
            Section {
                let checks = h.checks
                if checks.isEmpty {
                    Label("No SPF, DKIM or DMARC results in this email", systemImage: "questionmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        ForEach(checks) { c in
                            Label("\(c.name) \(c.result)", systemImage: c.passed ? "checkmark.seal.fill" : c.failed ? "xmark.seal.fill" : "minus.circle")
                                .font(Look.size(12.5, weight: .semibold))
                                .foregroundStyle(c.passed ? Color.green : c.failed ? Color.red : Color.secondary)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(Capsule().fill((c.passed ? Color.green : c.failed ? Color.red : Color.secondary).opacity(0.12)))
                        }
                    }
                }
                if let who = h.sentBy {
                    LabeledContent { Text(who).textSelection(.enabled) } label: { Label("Sent by", systemImage: "envelope") }
                }
                if let server = h.sendingServer {
                    LabeledContent { Text(server).textSelection(.enabled) } label: { Label("Sending server", systemImage: "server.rack") }
                }
                if let t = h.transit {
                    LabeledContent { Text(RawHeaders.took(t)) } label: { Label("Delivery time", systemImage: "clock") }
                }
                LabeledContent { Text("\(h.values("Received").count)") } label: { Label("Servers on the way", systemImage: "arrow.triangle.branch") }
            } header: { Text("In short") }

            Section {
                ForEach(shownFields) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        // Matches for the Find box show in bold (Paul, 13 Dec 2026).
                        HeadersSheet.marked(f.name, findWords).font(.system(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(Look.accent)
                        HeadersSheet.marked(f.value, findWords).font(.system(.caption, design: .monospaced))
                    }
                    .textSelection(.enabled)
                    .padding(.vertical, 2)
                }
            } header: { Text("All headers") }
        }
        .searchable(text: $find, prompt: "Find a header")
    }

    @ViewBuilder private func sourceView(_ h: RawHeaders) -> some View {
        ScrollView([.vertical, .horizontal]) {
            Text(h.source.count > 400_000 ? String(h.source.prefix(400_000)) + "\n…" : h.source)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
