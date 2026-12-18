// Colour themes (1.6, Paul 15 Dec 2026): the person picks the app's accent colour and, on iPhone and iPad, a
// matching app icon. Blue is the original look. The choice is kept on each device; the iPhone hands it to the
// Watch, and the widgets read it from their snapshot, so all three match.
// Shared by the app, the widgets and the Watch, so it only uses SwiftUI and UserDefaults.

import SwiftUI

enum Theme: String, CaseIterable, Identifiable, Codable {
    case blue, indigo, teal, green, orange, rose, purple, graphite

    static let key = "theme"
    var id: String { rawValue }

    /// The theme chosen on this device (Blue until the person picks another).
    static var current: Theme { Theme(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .blue }

    /// The name shown in Settings.
    var name: String {
        switch self {
        case .blue: return "Blue"
        case .indigo: return "Indigo"
        case .teal: return "Teal"
        case .green: return "Green"
        case .orange: return "Orange"
        case .rose: return "Rose"
        case .purple: return "Purple"
        case .graphite: return "Graphite"
        }
    }

    /// The accent as a hex string (RRGGBB), so it can travel to the Watch and the widgets.
    var hex: String {
        switch self {
        case .blue: return "2F5BD3"
        case .indigo: return "4F46E5"
        case .teal: return "0E8A8C"
        case .green: return "2A8A52"
        case .orange: return "D2601E"
        case .rose: return "D23A6A"
        case .purple: return "8840D0"
        case .graphite: return "5B6472"
        }
    }

    var colour: Color { Theme.colour(hex: hex) ?? Color(red: 0x2F / 255, green: 0x5B / 255, blue: 0xD3 / 255) }

    /// The iPhone and iPad app icon for this theme (nil is the original blue icon).
    var iconName: String? { self == .blue ? nil : "AppIcon-" + name }

    static func colour(hex: String) -> Color? {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// How the background behind the email list and reading pane looks, on top of the accent colour.
enum Paper: String, CaseIterable, Identifiable {
    /// The system's own white or dark grey.
    case system
    /// A soft cream, easier on the eye in light mode (dark mode is unchanged).
    case warm
    /// Pure black in dark mode, which saves battery on OLED iPhones (light mode is unchanged).
    case black

    static let key = "paper"
    var id: String { rawValue }
    static var current: Paper { Paper(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system }

    var name: String {
        switch self {
        case .system: return "Standard"
        case .warm: return "Warm paper"
        case .black: return "True black"
        }
    }
}
