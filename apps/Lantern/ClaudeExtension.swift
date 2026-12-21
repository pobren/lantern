// Add to Claude (1.8): saves a Claude Desktop extension (.mcpb) that connects Claude to JMAP Connect's AI apps server
// on this Mac. Claude runs extensions with its own Node, so nothing else needs installing (Paul, 21 Dec 2026: the
// copied setup needed Node, which most Macs don't have). The extension is a tiny bridge: Claude talks to it, and it
// passes each message on to http://127.0.0.1:7468/mcp with the key.

#if os(macOS)
import AppKit
import UniformTypeIdentifiers

enum ClaudeExtension {
    static func manifest(url: String, key: String) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.8"
        let object: [String: Any] = [
            "manifest_version": "0.2",
            "name": "jmap-connect",
            "display_name": "JMAP Connect",
            "version": version + ".0",
            "description": "Read, search and draft email in JMAP Connect on this Mac. It can't send or delete anything.",
            "author": ["name": "Paul O'Brien", "url": "https://jmapconnect.app"],
            "homepage": "https://jmapconnect.app",
            "server": [
                "type": "node",
                "entry_point": "server/index.js",
                "mcp_config": [
                    "command": "node",
                    "args": ["${__dirname}/server/index.js"],
                    "env": ["JMAP_CONNECT_URL": url, "JMAP_CONNECT_KEY": key]
                ]
            ],
            "tools": [
                ["name": "list_accounts", "description": "Your accounts and folders"],
                ["name": "search_emails", "description": "Find emails"],
                ["name": "read_email", "description": "Read one email"],
                ["name": "read_conversation", "description": "Read a whole conversation"],
                ["name": "create_draft", "description": "Save a draft for you to check and send"]
            ],
            "compatibility": ["platforms": ["darwin"]],
            "license": "Proprietary"
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The bridge. Plain Node with no packages: newline separated JSON in, JSON out.
    static let bridge = #"""
    const url = process.env.JMAP_CONNECT_URL;
    const key = process.env.JMAP_CONNECT_KEY;
    let buffer = "";
    process.stdin.setEncoding("utf8");
    process.stdin.on("data", (chunk) => {
      buffer += chunk;
      let i;
      while ((i = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, i).trim();
        buffer = buffer.slice(i + 1);
        if (line) forward(line);
      }
    });
    async function forward(line) {
      let id = null;
      try { id = JSON.parse(line).id ?? null; } catch (e) {}
      try {
        const r = await fetch(url, {
          method: "POST",
          headers: { "Content-Type": "application/json", "Accept": "application/json", "Authorization": "Bearer " + key },
          body: line
        });
        const text = await r.text();
        if (r.status === 202 || !text) return;
        if (!r.ok && id !== null) return reply(id, r.status === 401
          ? "JMAP Connect didn't accept the key. In JMAP Connect, open Settings, Reading and press Add to Claude again."
          : "JMAP Connect answered with an error (" + r.status + ").");
        process.stdout.write(text.replace(/\n/g, " ") + "\n");
      } catch (e) {
        if (id !== null) reply(id, "JMAP Connect isn't open on this Mac, or Let AI apps use my email is turned off in its Settings, Reading.");
      }
    }
    function reply(id, message) {
      process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, error: { code: -32000, message } }) + "\n");
    }
    """#

    /// Asks where to save it, writes the file and shows it in the Finder.
    @MainActor
    static func save(url: String, key: String, message: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "JMAP Connect.mcpb"
        panel.allowedContentTypes = [UTType(filenameExtension: "mcpb") ?? .zip]
        panel.message = message
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let zip = Zip.make([("manifest.json", Data(manifest(url: url, key: key).utf8)),
                            ("server/index.js", Data(bridge.utf8))])
        do {
            try zip.write(to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            NSSound.beep()
        }
    }
}

/// A plain zip (stored, not compressed): enough for two small files.
enum Zip {
    static func make(_ files: [(String, Data)]) -> Data {
        var out = Data(), central = Data()
        for (name, data) in files {
            let n = Data(name.utf8), crc = crc32(data), offset = UInt32(out.count)
            out += le32(0x04034b50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21)
            out += le32(crc) + le32(UInt32(data.count)) + le32(UInt32(data.count)) + le16(UInt16(n.count)) + le16(0) + n + data
            central += le32(0x02014b50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0x21)
            central += le32(crc) + le32(UInt32(data.count)) + le32(UInt32(data.count)) + le16(UInt16(n.count))
            central += le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(offset) + n
        }
        let start = UInt32(out.count)
        out += central
        out += le32(0x06054b50) + le16(0) + le16(0) + le16(UInt16(files.count)) + le16(UInt16(files.count))
        out += le32(UInt32(central.count)) + le32(start) + le16(0)
        return out
    }

    private static func le16(_ v: UInt16) -> Data { Data([UInt8(v & 0xff), UInt8(v >> 8)]) }
    private static func le32(_ v: UInt32) -> Data { Data((0..<4).map { UInt8((v >> (8 * $0)) & 0xff) }) }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}
#endif
