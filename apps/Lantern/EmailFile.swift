// Opening an email file (1.9): an .eml from Files or Finder, or an email attached to an email, read by the mail
// server (RFC 8621 Email/parse) and shown like any other email, with Save to folder (Email/import) to keep it.

import SwiftUI
import QuickLook
import UniformTypeIdentifiers

struct EmailFileRequest: Identifiable {
    enum Source { case file(URL), blob(String) }
    let id = UUID()
    let account: Account
    let source: Source
}

@MainActor
final class EmailFiles: ObservableObject {
    static let shared = EmailFiles()
    @Published var open: EmailFileRequest?

    /// An email file, by its extension or type.
    static func isEmail(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if url.pathExtension.lowercased() == "eml" { return true }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        return type?.conforms(to: .emailMessage) ?? false
    }

    /// An attachment that is itself an email (message/rfc822), such as a forwarded email.
    static func isEmail(_ a: Attachment) -> Bool {
        a.type.lowercased() == "message/rfc822" || a.name.lowercased().hasSuffix(".eml")
    }

    /// Opens an email file with the first account that can read it (the server does the reading).
    func openFile(_ url: URL, store: Store) {
        guard let account = store.accounts.first(where: { !store.isSample($0) })?.account ?? store.accounts.first?.account else { return }
        open = EmailFileRequest(account: account, source: .file(url))
    }
}

/// Shows the email file sheet wherever it's asked for.
struct EmailFileSheet: ViewModifier {
    @ObservedObject private var files = EmailFiles.shared
    @EnvironmentObject var store: Store

    func body(content: Content) -> some View {
        content.sheet(item: $files.open) { request in
            EmailFileView(request: request).environmentObject(store)
        }
    }
}

struct EmailFileView: View {
    let request: EmailFileRequest
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var parsed: ParsedEmail?
    @State private var problem: String?
    @State private var saved: String?
    @State private var preview: URL?

    var body: some View {
        NavigationStack {
            Group {
                if let parsed {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(parsed.subject.isEmpty ? String(localized: "No subject") : parsed.subject)
                                .font(Look.size(19, weight: .semibold)).textSelection(.enabled)
                            if let from = parsed.from.first {
                                Text(from.name.map { "\($0) <\(from.email)>" } ?? from.email).font(Look.size(14))
                            }
                            if !parsed.to.isEmpty {
                                Text("To \(parsed.to.map(\.email).joined(separator: ", "))").font(Look.size(13)).foregroundStyle(.secondary)
                            }
                            if let date = parsed.sentAt {
                                Text(date.formatted(date: .abbreviated, time: .shortened)).font(Look.size(13)).foregroundStyle(.secondary)
                            }
                            if let saved {
                                Label(saved, systemImage: "checkmark.circle.fill").font(Look.size(13)).foregroundStyle(.green)
                            }
                        }
                        .padding(.horizontal, 22).padding(.vertical, 14)
                        if !parsed.attachments.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(parsed.attachments) { a in
                                        Button { Task { preview = await store.file(a, account: request.account) } } label: {
                                            Label { (Text("\(a.name)  ") + Text(a.sizeText).foregroundColor(.secondary)).lineLimit(1) }
                                                icon: { Image(systemName: a.icon) }
                                                .font(Look.size(12.5))
                                                .padding(.horizontal, 10).frame(height: 30)
                                                .background(RoundedRectangle(cornerRadius: 8).fill(Look.ground))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 22)
                            }
                            .padding(.bottom, 10)
                        }
                        Divider()
                        EmailWebView(html: parsed.html, remoteImages: false)
                    }
                } else if let problem {
                    ContentUnavailableView(String(localized: "Couldn't open this email"), systemImage: "envelope.badge.shield.half.filled",
                                           description: Text(problem))
                } else {
                    ProgressView("Opening…")
                }
            }
            .navigationTitle(Text("Email file"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                ToolbarItem(placement: .primaryAction) {
                    if let parsed, let state = store.state(for: request.account) {
                        Menu {
                            ForEach(state.tree) { entry in
                                Button { save(parsed, into: entry.box, state: state) } label: {
                                    Label(String(repeating: "   ", count: entry.depth) + entry.box.name, systemImage: entry.box.icon)
                                }
                            }
                        } label: {
                            Label("Save to folder", systemImage: "tray.and.arrow.down")
                        }
                        .help("Save this email into one of your folders")
                    }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 560)
        .quickLookPreview($preview)
        .task { await load() }
    }

    private func load() async {
        guard let state = store.state(for: request.account) else { problem = String(localized: "Add an account first."); return }
        do {
            switch request.source {
            case .blob(let blobId):
                parsed = try await state.client.parse(blobId: blobId)
            case .file(let url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                parsed = try await state.client.open(eml: try Data(contentsOf: url))
            }
            if parsed == nil { problem = String(localized: "Your mail server can't read email files yet.") }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func save(_ email: ParsedEmail, into box: Mailbox, state: AccountState) {
        Task {
            do {
                try await state.client.importEmail(blobId: email.blobId, into: box.id, receivedAt: email.sentAt)
                saved = String(localized: "Saved in \(box.name)")
                await store.refresh()
            } catch {
                problem = error.localizedDescription
                parsed = nil
            }
        }
    }
}
