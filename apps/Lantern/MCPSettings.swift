// Settings, Reading on the Mac: AI apps (MCP). The server itself is MCPServer.swift.

#if os(macOS)
import SwiftUI
import AppKit

/// Settings, Reading on the Mac: turn it on, and copy what the AI app needs.
struct MCPSection: View {
    @ObservedObject private var server = MCPServer.shared
    @AppStorage(MCPServer.enabledKey) private var on = false
    @State private var copied: String?

    var body: some View {
        Section {
            Toggle(isOn: $on) { Label("Let AI apps use my email", systemImage: "point.3.connected.trianglepath.dotted") }
                .onChange(of: on) { _, now in if now { server.start() } else { server.stop() } }
            if on {
                LabeledContent("Address") {
                    HStack { Text(server.url).textSelection(.enabled).font(.callout.monospaced()); copy(server.url, "address") }
                }
                LabeledContent("Key") {
                    HStack {
                        Text(String(server.token.prefix(6)) + "…").font(.callout.monospaced())
                        copy(server.token, "key")
                        Button { server.newToken() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                            .buttonStyle(.borderless)
                            .help("Make a new key")
                    }
                }
                LabeledContent {
                    Button { ClaudeExtension.save(url: server.url, key: server.token, message: String(localized: "Save the extension, then drag it into Claude, Settings, Extensions, or double click it.")) } label: {
                        Label("Add to Claude", systemImage: "puzzlepiece.extension")
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Save the extension, then drag it into Claude, Settings, Extensions, or double click it.")
                } label: {
                    Text(verbatim: "Claude")
                    Text("Adds JMAP Connect to the Claude app")
                }
                LabeledContent {
                    Menu {
                        setup(claudeDesktop, "Claude Desktop")
                        setup(cursor, "Cursor")
                        setup("claude mcp add --transport http jmap-connect \(server.url) --header \"Authorization: Bearer \(server.token)\"", "Claude Code")
                    } label: {
                        Label(copied.map { _ in String(localized: "Copied") } ?? String(localized: "Copy setup"), systemImage: copied == nil ? "doc.on.doc" : "checkmark")
                    }
                    .fixedSize()
                } label: {
                    Text("Other AI apps")
                    Text("Cursor, Claude Code or Claude's own config file")
                }
                if let p = server.problem { Text(p).font(.caption).foregroundStyle(.red) }
                else if let used = server.lastUse { Text("Last used \(used.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary) }
            }
        } header: { Text("AI apps (MCP)") } footer: {
            Text("Claude, Cursor and other AI apps on this Mac can read and search your email and save drafts while JMAP Connect is open. They can't send or delete anything: drafts wait in Drafts for you. Only apps on this Mac with the key can connect.")
        }
    }

    /// The whole of Claude's config file when it has no other servers (Claude, Settings, Developer, Edit Config).
    private var claudeDesktop: String {
        """
        {
          "mcpServers": {
            "jmap-connect": {
              "command": "npx",
              "args": ["-y", "mcp-remote", "\(server.url)", "--header", "Authorization:Bearer \(server.token)"]
            }
          }
        }
        """
    }

    /// The whole of Cursor's mcp.json when it has no other servers.
    private var cursor: String {
        """
        {
          "mcpServers": {
            "jmap-connect": {
              "url": "\(server.url)",
              "headers": { "Authorization": "Bearer \(server.token)" }
            }
          }
        }
        """
    }

    /// One app in the Copy setup menu: copies its setup and shows Copied for a moment.
    private func setup(_ text: String, _ app: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = app
            Task { try? await Task.sleep(for: .seconds(2)); if copied == app { copied = nil } }
        } label: { Text(verbatim: app) }
    }

    private func copy(_ text: String, _ what: String, label: String? = nil) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = what
            Task { try? await Task.sleep(for: .seconds(2)); if copied == what { copied = nil } }
        } label: {
            if let label { Label(copied == what ? "Copied" : label, systemImage: copied == what ? "checkmark" : "doc.on.doc") }
            else { Image(systemName: copied == what ? "checkmark" : "doc.on.doc") }
        }
        .buttonStyle(.borderless)
        .help(label ?? String(localized: "Copy"))
    }
}
#endif
