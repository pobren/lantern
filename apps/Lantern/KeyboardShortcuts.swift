// Help > Keyboard shortcuts on the Mac (Chris W., community, 16 Dec 2026): every shortcut in one window, and how to
// change any of them in System Settings, which works for every menu command in any Mac app.

#if os(macOS)
import SwiftUI

struct KeyboardShortcutsView: View {
    private struct Shortcut: Identifiable { let name: LocalizedStringKey; let keys: String; var id: String { keys + "\(name)" } }
    private struct Group: Identifiable { let title: LocalizedStringKey; let items: [Shortcut]; var id: String { "\(title)" } }

    private let groups: [Group] = [
        Group(title: "Mail", items: [
            Shortcut(name: "New message", keys: "⌘N"),
            Shortcut(name: "Check for new mail", keys: "⌥⇧⌘R"),
            Shortcut(name: "Contacts", keys: "⌥⌘C"),
            Shortcut(name: "Print…", keys: "⌘P"),
            Shortcut(name: "Save as…", keys: "⇧⌘S"),
            Shortcut(name: "Undo", keys: "⌘Z"),
        ]),
        Group(title: "Message", items: [
            Shortcut(name: "Reply", keys: "⌘R"),
            Shortcut(name: "Reply all", keys: "⇧⌘R"),
            Shortcut(name: "Forward", keys: "⇧⌘F"),
            Shortcut(name: "Edit draft", keys: "⌘E"),
            Shortcut(name: "Archive", keys: "⌃⌘A"),
            Shortcut(name: "Delete", keys: "⌫ or ⌘⌫"),
            Shortcut(name: "Mark as spam", keys: "⇧⌘J"),
            Shortcut(name: "Move again", keys: "⌥⌘T"),
            Shortcut(name: "Mark as unread", keys: "⇧⌘U"),
            Shortcut(name: "Star", keys: "⇧⌘L"),
            Shortcut(name: "Mute conversation", keys: "⇧⌘M"),
            Shortcut(name: "Labels…", keys: "⇧⌘T"),
            Shortcut(name: "Show headers", keys: "⌥⌘U"),
        ]),
        Group(title: "Writing", items: [
            Shortcut(name: "Send", keys: "⌘↩"),
            Shortcut(name: "Bold", keys: "⌘B"),
            Shortcut(name: "Italic", keys: "⌘I"),
            Shortcut(name: "Underline", keys: "⌘U"),
            Shortcut(name: "Link", keys: "⌘K"),
            Shortcut(name: "Attach", keys: "⇧⌘A"),
        ]),
        Group(title: "Calendar", items: [
            Shortcut(name: "Back", keys: "⌘←"),
            Shortcut(name: "Forward", keys: "⌘→"),
        ]),
        Group(title: "Help", items: [
            Shortcut(name: "JMAP Connect Help", keys: "⌘?"),
            Shortcut(name: "Keyboard shortcuts", keys: "⌘/"),
        ]),
    ]

    var body: some View {
        Form {
            ForEach(groups) { g in
                Section(g.title) {
                    ForEach(g.items) { s in
                        LabeledContent(s.name) {
                            Text(s.keys).font(.body.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Text("To change one, open System Settings, Keyboard, Keyboard Shortcuts, App Shortcuts. Press +, choose JMAP Connect, type the menu command's name exactly as it's shown in the menu, then press the keys you'd like.")
                    .foregroundStyle(.secondary)
                Button {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                } label: { Label("Open Keyboard settings", systemImage: "keyboard") }
            } header: { Text("Change a shortcut") }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 520, idealHeight: 640)
    }
}
#endif
