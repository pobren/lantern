import SwiftUI

/// Your own reading toolbar on the Mac (Chris W.'s community idea #33): choose which buttons show above an email
/// and put them in your order, in Settings, Appearance. Apple's customisable toolbar (.toolbar(id:)) closed the
/// app when an email was clicked in builds 373 and 383, so this is our own list feeding an ordinary toolbar.
/// Kept on this device only. The More menu always shows, so nothing is ever out of reach.
@MainActor
final class ReadingToolbar: ObservableObject {
    static let shared = ReadingToolbar()
    private let d = UserDefaults.standard

    /// Every button, in the usual order.
    static let all = ["reply", "replyAll", "forward", "archive", "snooze", "delete", "move", "labels", "spam"]

    @Published var order: [String] { didSet { d.set(order, forKey: "readingToolbarOrder") } }
    @Published var hidden: Set<String> { didSet { d.set(Array(hidden), forKey: "readingToolbarHidden") } }

    private init() {
        let saved = d.stringArray(forKey: "readingToolbarOrder") ?? []
        // Keep the saved order, dropping anything unknown, and add any button that's new since at the end.
        let known = saved.filter { Self.all.contains($0) }
        order = known + Self.all.filter { !known.contains($0) }
        hidden = Set(d.stringArray(forKey: "readingToolbarHidden") ?? [])
    }

    /// The buttons to show, in order.
    var shown: [String] { order.filter { !hidden.contains($0) } }

    var isUsual: Bool { order == Self.all && hidden.isEmpty }

    func move(_ id: String, by step: Int) {
        guard let i = order.firstIndex(of: id), order.indices.contains(i + step) else { return }
        order.swapAt(i, i + step)
    }

    /// A button dropped on another in Settings goes just above it (1.8).
    func drop(_ dragged: String, onto target: String) {
        guard dragged.hasPrefix("t/") else { return }
        let id = String(dragged.dropFirst(2))
        guard order.contains(id) else { return }
        order.removeAll { $0 == id }
        guard let j = order.firstIndex(of: target) else { order.append(id); return }
        order.insert(id, at: j)
    }

    func reset() { order = Self.all; hidden = [] }

    static func name(_ id: String) -> String {
        switch id {
        case "reply": String(localized: "Reply")
        case "replyAll": String(localized: "Reply all")
        case "forward": String(localized: "Forward")
        case "archive": String(localized: "Archive")
        case "snooze": String(localized: "Snooze")
        case "delete": String(localized: "Delete")
        case "move": String(localized: "Move to")
        case "labels": String(localized: "Labels")
        default: String(localized: "Mark as spam")
        }
    }

    static func icon(_ id: String) -> String {
        switch id {
        case "reply": "arrowshape.turn.up.left"
        case "replyAll": "arrowshape.turn.up.left.2"
        case "forward": "arrowshape.turn.up.right"
        case "archive": "archivebox"
        case "snooze": "clock"
        case "delete": "trash"
        case "move": "folder"
        case "labels": "tag"
        default: "xmark.bin"
        }
    }
}

#if os(macOS)
/// Settings, Appearance on the Mac: which toolbar buttons show above an email, and in what order.
struct ReadingToolbarSettings: View {
    @ObservedObject private var bar = ReadingToolbar.shared

    var body: some View {
        Section {
            ForEach(Array(bar.order.enumerated()), id: \.element) { i, id in
                ArrangeRow(name: ReadingToolbar.name(id), icon: ReadingToolbar.icon(id), depth: 0,
                           shown: !bar.hidden.contains(id),
                           toggle: { on in if on { bar.hidden.remove(id) } else { bar.hidden.insert(id) } },
                           up: i > 0 ? { bar.move(id, by: -1) } : nil,
                           down: i < bar.order.count - 1 ? { bar.move(id, by: 1) } : nil,
                           dragID: "t/" + id,
                           dropped: { bar.drop($0, onto: id) })
            }
            Button { bar.reset() } label: { Label("Show every button in the usual order", systemImage: "arrow.counterclockwise") }
                .disabled(bar.isUsual)
        } header: { Text("Toolbar") } footer: {
            Text("Choose the buttons above an email and drag them into your order. Everything else is still in the More menu and the Message menu.")
        }
    }
}
#endif
