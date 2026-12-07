// Writing in a window of its own (feedback from a 1.2 reader, 6 Dec 2026: "how can I reference my email while
// writing?"). On the Mac every new email, reply and forward opens in its own window, so the main window stays free
// to read, search and swipe, and several emails can be on the go at once. On iPad the email starts as a sheet, with
// a button to move it into a window of its own. The iPhone keeps the sheet.
// Windows carry only the draft's id: the draft itself waits here until its window picks it up.

import SwiftUI

@MainActor
final class ComposeWindows {
    static let shared = ComposeWindows()
    private var waiting: [UUID: ComposeDraft] = [:]

    /// Hands a draft to the window about to open for it.
    func hold(_ draft: ComposeDraft) { waiting[draft.id] = draft }

    /// The draft for a window that's opening, once.
    func take(_ id: UUID) -> ComposeDraft? { waiting.removeValue(forKey: id) }
}

/// The contents of a compose window: the email it was opened with, or a note if there's nothing to show
/// (a window macOS or iPadOS brought back after the app was closed: the email is safe in Drafts).
struct ComposeWindow: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var draft: ComposeDraft?
    @State private var looked = false

    var body: some View {
        // A ZStack, not a Group: an empty Group is no view at all, so .onAppear never fired and the window stayed blank.
        ZStack {
            if let draft {
                ComposeView(draft: draft, inWindow: true)
            } else if looked {
                VStack(spacing: 10) {
                    Image(systemName: "tray.full").font(.largeTitle).foregroundStyle(.secondary)
                    Text("This email is in your Drafts folder.").foregroundStyle(.secondary)
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            guard !looked else { return }
            draft = ComposeWindows.shared.take(id)
            looked = true
        }
    }
}

/// Shows an email being written: in a window of its own on the Mac, as a sheet on iPhone and iPad.
struct ComposePresenter: ViewModifier {
    @EnvironmentObject var store: Store
    @Binding var draft: ComposeDraft?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content.onChange(of: draft?.id) { _, _ in
            guard let d = draft else { return }
            ComposeWindows.shared.hold(d)
            openWindow(value: d.id)
            draft = nil
        }
        #else
        content.sheet(item: $draft) { d in ComposeView(draft: d).environmentObject(store) }
        #endif
    }
}

extension View {
    /// Where new emails, replies and forwards open (see ComposePresenter).
    func composing(_ draft: Binding<ComposeDraft?>) -> some View { modifier(ComposePresenter(draft: draft)) }
}
