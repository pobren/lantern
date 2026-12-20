// Settings, Appearance (1.6, Paul 15 Dec 2026): colour themes, a matching app icon on iPhone and iPad, a Background
// choice (Standard, Warm paper, True black) and how emails look in dark mode. Everything is kept on this device.

import SwiftUI
#if os(iOS)
import UIKit
import WidgetKit
#endif

struct AppearanceSettings: View {
    @EnvironmentObject var store: Store
    @AppStorage(Theme.key) private var theme = Theme.blue
    @AppStorage(Paper.key) private var paper = Paper.system
    @AppStorage(DarkEmails.key) private var darkEmails = true
    #if os(iOS)
    @AppStorage(AppearanceSettings.iconKey) private var matchIcon = true
    #endif
    static let iconKey = "themeIcon"

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 12)], spacing: 14) {
                ForEach(Theme.allCases) { t in
                    Button { pick(t) } label: { Swatch(theme: t, chosen: t == theme) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(t.name.localised)
                        .accessibilityAddTraits(t == theme ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            #if os(iOS)
            Toggle(isOn: $matchIcon) { Label("Match the app icon", systemImage: "app.badge") }
                .onChange(of: matchIcon) { _, _ in Self.applyIcon() }
            #endif
        } header: { Text("Colour") } footer: {
            #if os(iOS)
            Text("Buttons, links and unread dots take this colour, on your Apple Watch and widgets too.")
            #else
            Text("Buttons, links and unread dots take this colour.")
            #endif
        }
        Section {
            Picker(selection: $paper) {
                ForEach(Paper.allCases) { p in Text(p.name).tag(p) }
            } label: {
                Label("Background", systemImage: "rectangle.fill.on.rectangle.fill")
            }
            .onChange(of: paper) { _, _ in store.objectWillChange.send() }
        } footer: {
            Text("Warm paper gives light mode a soft cream background. True black makes dark mode pure black, which saves battery on iPhones with OLED screens.")
        }
        Section {
            Toggle(isOn: $darkEmails) { Label("Dark emails in dark mode", systemImage: "moon.fill") }
        } footer: {
            Text("Draws emails dark when your device is in dark mode. Some newsletters are designed for white: use Show as sent on any email to see it the way it was sent.")
        }
        #if os(macOS)
        ReadingToolbarSettings()
        #endif
        SidebarSettings()
    }

    private func pick(_ t: Theme) {
        theme = t
        // Views that take the colour straight from Look redraw with the store.
        store.objectWillChange.send()
        #if os(iOS)
        Self.applyIcon()
        store.saveWidget()
        WatchLink.shared.send()
        #endif
    }

    #if os(iOS)
    /// Sets the Home Screen icon to the theme's, or back to the original when matching is off. iOS shows its own
    /// short note that the icon changed.
    @MainActor static func applyIcon() {
        let match = UserDefaults.standard.object(forKey: iconKey) as? Bool ?? true
        // Website clips and shots: no "you have changed the icon" alert over the screen being filmed.
        guard !Demo.launchedForScreens else { return }
        let wanted = match ? Theme.current.iconName : nil
        guard UIApplication.shared.supportsAlternateIcons, UIApplication.shared.alternateIconName != wanted else { return }
        UIApplication.shared.setAlternateIconName(wanted) { _ in }
    }
    #endif

    private struct Swatch: View {
        let theme: Theme
        let chosen: Bool
        var body: some View {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(theme.colour).frame(width: 40, height: 40)
                    if chosen {
                        Circle().strokeBorder(theme.colour, lineWidth: 2.5).frame(width: 50, height: 50)
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 52, height: 52)
                Text(theme.name).font(.caption).foregroundStyle(chosen ? .primary : .secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
    }
}

/// Dark mode for emails: when the device is dark, an email is drawn on a dark background with light text, unless the
/// person turned it off or chose Show as sent for that email.
enum DarkEmails {
    static let key = "darkEmails"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// Added to an email's page in dark mode. Emails that set their own colours get them softened, not repainted
    /// pixel by pixel: backgrounds go dark, text goes light, pictures stay as they are.
    static let css = """
    <style id="jc-dark">
    :root { color-scheme: dark; }
    html, body { background: #1c1c1e !important; color: #e5e5ea !important; }
    body *:not(img):not(svg):not(video):not(picture):not(canvas) {
      background-color: transparent !important; color: inherit !important; border-color: #3a3a3c !important;
    }
    a, a * { color: #7ea2ff !important; }
    blockquote { border-left-color: #48484a !important; }
    img { filter: brightness(0.92); }
    </style>
    """
}
