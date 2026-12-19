// Large file links (Alister Cameron's idea, 17 Dec 2026; Paul: "proceed for 1.7").
// Files over a size you choose go to your own S3 compatible storage (Cloudflare R2, Backblaze B2, Wasabi, AWS S3,
// Hetzner, MinIO and others) and the email carries a link instead, so email isn't used as file storage.
// The storage details and keys are kept in iCloud Keychain (end to end encrypted, so your other iPhone, iPad and Mac
// get them too). Files go straight from this device to your storage: nothing passes through us.

import Foundation
import CryptoKit
import Network
import Security
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Where large files go and when. Saved as one item in iCloud Keychain, because it holds the secret key.
struct LargeFileSettings: Codable, Equatable {
    var on = false
    /// The storage's S3 address without the bucket, such as https://<account id>.r2.cloudflarestorage.com.
    var endpoint = ""
    /// "auto" for Cloudflare R2; the region name for the others (us-west-004, eu-central-1 …).
    var region = "auto"
    var bucket = ""
    var accessKey = ""
    var secretKey = ""
    /// The public address the bucket's files open from, such as https://files.example.com.
    var publicBase = ""
    /// Files this size or bigger go as links. In megabytes.
    var thresholdMB = 10
    /// Delete links after this many days. 0 keeps them.
    var keepDays = 0

    var complete: Bool {
        [endpoint, region, bucket, accessKey, secretKey, publicBase].allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            && URL(string: LargeFiles.tidy(endpoint))?.host != nil && URL(string: LargeFiles.tidy(publicBase))?.host != nil
    }
}

/// A file sent as a link, kept on this device so it can be found and deleted later.
struct SharedLink: Codable, Identifiable, Hashable {
    var id: String { key }
    let key: String
    let name: String
    let size: Int
    let url: String
    let added: Date
    let expires: Date?
}

enum LargeFiles {
    /// Emails over this can't be sent by most mail servers, so bigger files always go as links once storage is set up.
    static let mailLimit = 25_000_000
    /// A single upload to S3 storage tops out at 5 GB.
    static let uploadLimit: Int64 = 5_000_000_000
    private static let service = "dev.paulobrien.lantern.largefiles"
    private static let sharedKey = "largeFiles.shared"

    // MARK: Settings in iCloud Keychain

    private static func base() -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "storage", kSecAttrSynchronizable as String: kCFBooleanTrue as Any]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }

    static func load() -> LargeFileSettings {
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let s = try? JSONDecoder().decode(LargeFileSettings.self, from: data) else { return LargeFileSettings() }
        return s
    }

    static func save(_ s: LargeFileSettings) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        let q = base()
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecAttrLabel as String] = "JMAP Connect: large file storage"
        SecItemAdd(add as CFDictionary, nil)
    }

    static func forget() { SecItemDelete(base() as CFDictionary) }

    /// "https://x.com/" → "https://x.com", and https:// added when it was left off.
    static func tidy(_ address: String) -> String {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while a.hasSuffix("/") { a.removeLast() }
        if !a.isEmpty, !a.lowercased().hasPrefix("http://"), !a.lowercased().hasPrefix("https://") { a = "https://" + a }
        return a
    }

    /// Whether a file this size goes as a link rather than an attachment.
    static func shouldLink(_ size: Int64) -> Bool {
        let s = load()
        guard s.on, s.complete else { return false }
        return size >= Int64(s.thresholdMB) * 1_000_000 || size > Int64(mailLimit)
    }

    // MARK: Shared files

    static var shared: [SharedLink] {
        guard let data = UserDefaults.standard.data(forKey: sharedKey),
              let list = try? JSONDecoder().decode([SharedLink].self, from: data) else { return [] }
        return list
    }

    private static func setShared(_ list: [SharedLink]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: sharedKey)
    }

    private static func remember(_ link: SharedLink) { setShared([link] + shared) }

    /// Deletes a link's file from storage, then forgets it.
    static func delete(_ link: SharedLink) async throws {
        let s = load()
        let (data, response) = try await URLSession.shared.data(for: S3(s).request("DELETE", key: link.key))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 404: already gone (deleted by hand, or by the storage's own clean up).
        guard (200..<300).contains(code) || code == 404 else { throw S3.problem(code, data, bucket: s.bucket) }
        setShared(shared.filter { $0.key != link.key })
    }

    /// Links past their date are deleted from storage. Runs when the app opens.
    static func removeExpired() async {
        let now = Date()
        for link in shared where (link.expires ?? .distantFuture) < now {
            try? await delete(link)
        }
    }

    // MARK: Sending a file

    /// Uploads a file and gives back the lines that go in the email.
    static func upload(_ file: URL, name: String, type: String, size: Int64, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let s = load()
        guard size <= uploadLimit else { throw LinkError.tooBig(name) }
        let key = "jc/" + random(20) + "/" + safeName(name)
        var request = S3(s).request("PUT", key: key)
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        #if os(iOS)
        // Keeps going for a while if you switch to another app as it sends.
        let background = await UIApplication.shared.beginBackgroundTask(withName: "Large file link")
        defer { Task { @MainActor in UIApplication.shared.endBackgroundTask(background) } }
        #endif
        let watcher = UploadProgress(progress)
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: file, delegate: watcher)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw S3.problem(code, data, bucket: s.bucket) }
        let url = tidy(s.publicBase) + "/" + S3.encode(key)
        let expires = s.keepDays > 0 ? Calendar.current.date(byAdding: .day, value: s.keepDays, to: Date()) : nil
        remember(SharedLink(key: key, name: name, size: Int(size), url: url, added: Date(), expires: expires))
        let sizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        var lines = "📎 \(name), \(sizeText)\n\(url)"
        if let expires {
            lines += "\n" + String(localized: "Download until \(When.dayYear(expires))")
        }
        return lines
    }

    /// Checks the storage works: uploads a tiny file, opens it from the public address, then deletes it.
    static func test(_ s: LargeFileSettings) async throws {
        let key = "jc/test-" + random(12) + ".txt"
        let words = Data("JMAP Connect large file links test".utf8)
        let s3 = S3(s)
        var put = s3.request("PUT", key: key)
        put.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: put, from: words)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw S3.problem(code, data, bucket: s.bucket) }
        defer { Task { _ = try? await URLSession.shared.data(for: s3.request("DELETE", key: key)) } }
        guard let open = URL(string: tidy(s.publicBase) + "/" + S3.encode(key)) else { throw LinkError.publicAddress }
        var get = URLRequest(url: open)
        get.cachePolicy = .reloadIgnoringLocalCacheData
        let (back, answer) = try await URLSession.shared.data(for: get)
        guard (answer as? HTTPURLResponse)?.statusCode == 200, back == words else { throw LinkError.publicAddress }
    }

    private static func random(_ n: Int) -> String {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in letters[Int(rng.next(upperBound: UInt32(letters.count)))] })
    }

    /// The file's own name, without anything that would break the link.
    private static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\?#%\"<>|:*").union(.controlCharacters)).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "file" : String(trimmed.prefix(150))
    }

    // MARK: Mobile data

    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor()
        m.start(queue: DispatchQueue(label: "largefiles.path"))
        return m
    }()

    /// Start watching early, so the answer is ready by the time a file is picked.
    static func watchNetwork() { _ = monitor }

    /// On mobile data (or a hotspot): big uploads ask first.
    static var onMobileData: Bool { monitor.currentPath.isExpensive }
}

enum LinkError: LocalizedError {
    case tooBig(String)
    case publicAddress
    var errorDescription: String? {
        switch self {
        case .tooBig(let name): return String(localized: "\(name) is over 5 GB, too big to send as a link.")
        case .publicAddress: return String(localized: "The test file uploaded, but didn't open from the public link address. Check the address, and that the bucket allows public access.")
        }
    }
}

/// Reports how much of an upload has gone.
private final class UploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @Sendable (Double) -> Void
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        report(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

/// Just enough of the S3 API to put and delete files, signed with AWS Signature Version 4 (which R2, B2, Wasabi,
/// MinIO and the rest all accept). Path style addresses (endpoint/bucket/key) work everywhere.
struct S3 {
    let settings: LargeFileSettings

    init(_ settings: LargeFileSettings) { self.settings = settings }

    func request(_ method: String, key: String, now: Date = Date()) -> URLRequest {
        let path = "/" + S3.encode(settings.bucket.trimmingCharacters(in: .whitespaces)) + "/" + S3.encode(key)
        let url = URL(string: LargeFiles.tidy(settings.endpoint) + path)!
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let stamp = S3.stamp(now)
        let day = String(stamp.prefix(8))
        let payload = "UNSIGNED-PAYLOAD"
        var host = url.host ?? ""
        if let port = url.port { host += ":\(port)" }
        let region = settings.region.trimmingCharacters(in: .whitespaces)
        let signed = "host;x-amz-content-sha256;x-amz-date"
        // The path signed must be exactly what goes over the wire, which is the encoded path itself.
        let canonical = [method, url.path(percentEncoded: true), "",
                         "host:\(host)", "x-amz-content-sha256:\(payload)", "x-amz-date:\(stamp)", "",
                         signed, payload].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", stamp, scope, S3.hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var k = S3.hmac(Data("AWS4\(settings.secretKey.trimmingCharacters(in: .whitespaces))".utf8), day)
        k = S3.hmac(k, region)
        k = S3.hmac(k, "s3")
        k = S3.hmac(k, "aws4_request")
        let signature = S3.hex(S3.hmac(k, toSign))
        r.setValue(payload, forHTTPHeaderField: "x-amz-content-sha256")
        r.setValue(stamp, forHTTPHeaderField: "x-amz-date")
        r.setValue("AWS4-HMAC-SHA256 Credential=\(settings.accessKey.trimmingCharacters(in: .whitespaces))/\(scope), SignedHeaders=\(signed), Signature=\(signature)",
                   forHTTPHeaderField: "Authorization")
        return r
    }

    /// Each part of a path encoded the way S3 signs it: letters, digits and - . _ ~ kept, / kept between parts.
    static func encode(_ path: String) -> String {
        let keep = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.addingPercentEncoding(withAllowedCharacters: keep) ?? String($0) }
            .joined(separator: "/")
    }

    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: date)
    }

    static func hmac(_ key: Data, _ text: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
    }

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The storage's own error, in plain words.
    static func problem(_ status: Int, _ body: Data, bucket: String) -> Error {
        let xml = String(data: body, encoding: .utf8) ?? ""
        func tag(_ name: String) -> String? {
            guard let a = xml.range(of: "<\(name)>"), let b = xml.range(of: "</\(name)>", range: a.upperBound..<xml.endIndex) else { return nil }
            return String(xml[a.upperBound..<b.lowerBound])
        }
        let words: String
        switch tag("Code") {
        case "SignatureDoesNotMatch": words = String(localized: "The secret key doesn't match the access key.")
        case "InvalidAccessKeyId": words = String(localized: "The storage doesn't recognise that access key.")
        case "NoSuchBucket": words = String(localized: "There's no bucket called \(bucket).")
        case "AccessDenied": words = String(localized: "That key isn't allowed to add files to this bucket.")
        case "AuthorizationHeaderMalformed": words = String(localized: "Check the region. Cloudflare R2 uses auto.")
        default:
            let detail = tag("Message") ?? HTTPURLResponse.localizedString(forStatusCode: status)
            words = String(localized: "The storage said: \(detail)")
        }
        return NSError(domain: "LargeFiles", code: status, userInfo: [NSLocalizedDescriptionKey: words])
    }
}

// MARK: Settings

/// Settings, Sending: where large files go.
struct LargeFilesSection: View {
    @State private var s = LargeFiles.load()
    @State private var testing = false
    @State private var result: String?
    @State private var passed = false
    @State private var links = LargeFiles.shared
    @State private var showSecret = false

    var body: some View {
        Section {
            Toggle("Send large files as links", isOn: $s.on)
            if s.on {
                TextField("Storage address", text: $s.endpoint, prompt: Text(verbatim: "https://…r2.cloudflarestorage.com"))
                    .addressField()
                TextField("Region", text: $s.region, prompt: Text(verbatim: "auto"))
                    .addressField()
                TextField("Bucket", text: $s.bucket)
                    .addressField()
                TextField("Access key", text: $s.accessKey)
                    .addressField()
                HStack {
                    if showSecret {
                        TextField("Secret key", text: $s.secretKey).addressField()
                    } else {
                        SecureField("Secret key", text: $s.secretKey)
                    }
                    Button { showSecret.toggle() } label: {
                        Image(systemName: showSecret ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showSecret ? "Hide" : "Show")
                }
                TextField("Public link address", text: $s.publicBase, prompt: Text(verbatim: "https://files.example.com"))
                    .addressField()
                Picker("Send as a link from", selection: $s.thresholdMB) {
                    ForEach([1, 5, 10, 20], id: \.self) { mb in Text(verbatim: "\(mb) MB").tag(mb) }
                }
                Picker("Delete links after", selection: $s.keepDays) {
                    Text("Never").tag(0)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                }
                HStack {
                    Button {
                        testing = true; result = nil
                        let now = s
                        Task {
                            do { try await LargeFiles.test(now); passed = true; result = String(localized: "All working. Large files will go as links.") }
                            catch { passed = false; result = error.localizedDescription }
                            testing = false
                        }
                    } label: { Label(testing ? "Testing" : "Test", systemImage: "checkmark.seal") }
                    .disabled(!s.complete || testing)
                    if testing { ProgressView().controlSize(.small) }
                }
                if let result {
                    Label(result, systemImage: passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(passed ? .green : .red)
                }
            }
        } header: {
            Text("Large files")
        } footer: {
            Text("Files from the size you choose (and any over 25 MB) go to your own S3 compatible storage, such as Cloudflare R2 or Backblaze B2, and the email gets a link instead. Anyone with the link can download the file. Your keys are kept in iCloud Keychain and files go straight to your storage, never through us.")
        }
        .onChange(of: s) { _, new in LargeFiles.save(new); result = nil }
        if !links.isEmpty {
            Section("Files sent as links") {
                ForEach(links) { link in SharedLinkRow(link: link) { links = LargeFiles.shared } }
            }
        }
    }
}

private struct SharedLinkRow: View {
    let link: SharedLink
    let changed: () -> Void
    @State private var deleting = false
    @State private var asking = false
    @State private var copied = false
    @State private var problem: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(link.name).lineLimit(1).truncationMode(.middle)
                Group {
                    if let expires = link.expires {
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(link.size), countStyle: .file)), until \(When.dayYear(expires))")
                    } else {
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(link.size), countStyle: .file)), sent \(When.dayYear(link.added))")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            Button {
                copy(link.url)
                // A tick and "Copied" for two seconds, so you can see it worked. (Paul, 19 Dec.)
                withAnimation { copied = true }
                Task { try? await Task.sleep(for: .seconds(2)); withAnimation { copied = false } }
            } label: {
                if copied { Label("Copied", systemImage: "checkmark").labelStyle(.titleAndIcon).foregroundStyle(.green) }
                else { Label("Copy link", systemImage: "doc.on.doc").labelStyle(.iconOnly) }
            }
                .buttonStyle(.borderless)
            Button(role: .destructive) { asking = true } label: { Label("Delete", systemImage: "trash") }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(deleting)
        }
        .confirmationDialog("Delete \(link.name)?", isPresented: $asking) {
            Button(role: .destructive) {
                deleting = true
                Task {
                    do { try await LargeFiles.delete(link); changed() }
                    catch { problem = error.localizedDescription }
                    deleting = false
                }
            } label: { Label("Delete file", systemImage: "trash") }
        } message: {
            Text("The link in emails you've sent will stop working.")
        }
    }

    private func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

private extension View {
    /// Addresses and keys: no capitals or corrections.
    func addressField() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        #else
        self.autocorrectionDisabled()
        #endif
    }
}

/// The link block ("📎 name, size", the address, maybe "Download until …") shown in sent emails as a neat file
/// card with a Download button, and kept on its own lines above the signature. (Paul, 19 Dec: the plain link
/// "doesn't look the best".)
enum LinkCard {
    /// Whether the text has a link block, so the email goes out with an HTML part.
    static func used(in text: String) -> Bool {
        let lines = text.components(separatedBy: "\n")
        return lines.indices.contains { card(lines, at: $0) != nil }
    }

    /// The block starting at line i: its name and size line, address and expiry line, and how many lines it takes.
    static func card(_ lines: [String], at i: Int) -> (title: String, url: String, until: String?, count: Int)? {
        guard i + 1 < lines.count else { return nil }
        let title = lines[i].trimmingCharacters(in: .whitespaces)
        let url = lines[i + 1].trimmingCharacters(in: .whitespaces)
        guard title.hasPrefix("📎 "), url.hasPrefix("https://"), !url.contains(" ") else { return nil }
        if i + 2 < lines.count, isUntil(lines[i + 2]) { return (title, url, lines[i + 2].trimmingCharacters(in: .whitespaces), 3) }
        return (title, url, nil, 2)
    }

    /// "Download until 18 Jan 2027" in the app's language, found by its words either side of the date.
    private static func isUntil(_ line: String) -> Bool {
        let parts = String(localized: "Download until \("\u{1}")").components(separatedBy: "\u{1}")
        guard parts.count == 2 else { return false }
        let l = line.trimmingCharacters(in: .whitespaces)
        return !l.isEmpty && l.hasPrefix(parts[0]) && l.hasSuffix(parts[1]) && l.count > parts[0].count + parts[1].count
    }

    /// The card as email-safe HTML (a table with inline styles, which every mail app shows the same way).
    static func html(title: String, url: String, until: String?) -> String {
        let e = JMAPClient.escape
        var name = String(title.dropFirst(2))
        var size = ""
        if let comma = name.range(of: ", ", options: .backwards) {
            size = String(name[comma.upperBound...])
            name = String(name[..<comma.lowerBound])
        }
        let detail = [size, until ?? ""].filter { !$0.isEmpty }.map { e($0) }.joined(separator: " · ")
        let button = e(String(localized: "Download"))
        return """
        <table role="presentation" cellpadding="0" cellspacing="0" border="0" style="border-collapse: separate; border: 1px solid #d5dae1; border-radius: 10px; margin: 10px 0; max-width: 480px; width: 100%;"><tr>\
        <td style="padding: 12px 0 12px 14px; width: 40px; vertical-align: middle; font-size: 26px; line-height: 1;">📄</td>\
        <td style="padding: 12px 10px; vertical-align: middle; font-family: -apple-system, Helvetica, Arial, sans-serif;">\
        <div style="font-size: 14px; font-weight: 600; color: #1f2937; word-break: break-all;">\(e(name))</div>\
        <div style="font-size: 12px; color: #6b7280; margin-top: 2px;">\(detail)</div></td>\
        <td style="padding: 12px 14px 12px 0; vertical-align: middle; text-align: right; white-space: nowrap;">\
        <a href="\(e(url))" style="display: inline-block; background: #2563eb; color: #ffffff; text-decoration: none; font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 13px; font-weight: 600; padding: 8px 14px; border-radius: 8px;">⬇ \(button)</a></td>\
        </tr></table>
        """
    }

    /// The name and size from a block's first line ("📎 name, size"), for the chip in compose.
    static func title(of block: String) -> (name: String, size: String) {
        var name = String((block.components(separatedBy: "\n").first ?? "").trimmingCharacters(in: .whitespaces).dropFirst(2))
        var size = ""
        if let comma = name.range(of: ", ", options: .backwards) {
            size = String(name[comma.upperBound...])
            name = String(name[..<comma.lowerBound])
        }
        return (name, size)
    }

    /// Takes the link blocks out of a saved text, for compose to show them as chips: the text without them
    /// (blank lines they leave tidied up) and the blocks in order.
    static func split(_ text: String) -> (text: String, blocks: [String]) {
        let lines = text.components(separatedBy: "\n")
        var kept: [String] = [], blocks: [String] = []
        var i = 0
        while i < lines.count {
            if let c = card(lines, at: i) {
                blocks.append(lines[i..<(i + c.count)].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n"))
                i += c.count
                // Drop the blank line that separated it, so no gap is left behind.
                if i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).isEmpty,
                   let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
            } else {
                kept.append(lines[i]); i += 1
            }
        }
        guard !blocks.isEmpty else { return (text, []) }
        return (kept.joined(separator: "\n"), blocks)
    }

    /// The text with the block put on its own lines above the signature ("-- "), or after what's written
    /// when there's no signature, with a blank line either side. Further files go below the ones already there.
    static func place(_ block: String, in text: String) -> String {
        var head = text, tail = ""
        if text.hasPrefix("-- \n") { head = ""; tail = text }
        else if let sig = text.range(of: "\n-- \n") { head = String(text[..<sig.lowerBound]); tail = String(text[text.index(after: sig.lowerBound)...]) }
        else if let quote = text.range(of: #"\n\n([^\n]*\n>|-{3,}[^\n]*\n)"#, options: .regularExpression) {
            // A reply or forward with no signature: above the quoted or forwarded email.
            head = String(text[..<quote.lowerBound]); tail = String(text[text.index(quote.lowerBound, offsetBy: 2)...])
        }
        while let last = head.last, last.isWhitespace { head.removeLast() }
        let top = head.isEmpty ? "\n\n" : head + "\n\n"
        return top + block + (tail.isEmpty ? "\n" : "\n\n" + tail)
    }
}
