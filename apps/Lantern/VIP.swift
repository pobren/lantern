// VIPs, VIP only alerts and pause inbox (Paul, 10 Dec 2026).
//
// Mark the people who matter as VIPs. Then:
// - VIP only alerts: only VIPs set off an alert. Everyone else's mail still arrives, quietly.
// - Pause inbox: new mail from everyone but VIPs stays out of sight until a time you choose, so you can get on with
//   something. Nothing moves on the server: the mail sits in the inbox as usual (webmail shows it) and appears here
//   the moment the pause ends.
// It's all kept on this device. Instant alerts check VIPs on the phone itself, so our relay learns nothing new.

import Foundation
import SwiftUI
import UserNotifications

@MainActor
final class Quiet: ObservableObject {
    static let shared = Quiet()

    private let vipsKey = "vips"
    private let vipOnlyKey = "vipOnlyAlerts"
    private let untilKey = "pausedUntil"
    private let sinceKey = "pausedSince"

    @Published private(set) var vips: Set<String>
    @Published var vipOnly: Bool { didSet { UserDefaults.standard.set(vipOnly, forKey: vipOnlyKey); share() } }
    @Published private(set) var pausedUntil: Date?
    @Published private(set) var pausedSince: Date?

    private init() {
        vips = Set(UserDefaults.standard.stringArray(forKey: vipsKey) ?? [])
        vipOnly = UserDefaults.standard.bool(forKey: vipOnlyKey)
        pausedUntil = UserDefaults.standard.object(forKey: untilKey) as? Date
        pausedSince = UserDefaults.standard.object(forKey: sinceKey) as? Date
    }

    // MARK: VIPs

    func isVIP(_ address: String) -> Bool { vips.contains(address.lowercased()) }

    func setVIP(_ address: String, _ on: Bool) {
        let a = address.lowercased().trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        if on { vips.insert(a) } else { vips.remove(a) }
        UserDefaults.standard.set(Array(vips).sorted(), forKey: vipsKey)
        share()
    }

    // MARK: Pause inbox

    var paused: Bool { (pausedUntil ?? .distantPast) > Date() }

    /// Pauses until `date` (`.distantFuture` for until you resume).
    func pause(until date: Date) {
        if !paused { pausedSince = Date(); UserDefaults.standard.set(pausedSince, forKey: sinceKey) }
        pausedUntil = date
        UserDefaults.standard.set(date, forKey: untilKey)
        share()
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["inbox-back"])
        guard date != .distantFuture else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Your inbox is back")
        content.body = String(localized: "Mail that came in while it was paused is waiting.")
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        center.add(UNNotificationRequest(identifier: "inbox-back", content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
    }

    func resume() {
        pausedUntil = nil
        pausedSince = nil
        UserDefaults.standard.removeObject(forKey: untilKey)
        UserDefaults.standard.removeObject(forKey: sinceKey)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["inbox-back"])
        share()
    }

    /// The choices in the Pause inbox menu.
    struct PauseChoice: Identifiable { let title: String; let date: Date; var id: String { title } }

    static func pauseChoices(now: Date = Date(), calendar: Calendar = .current) -> [PauseChoice] {
        func at(_ hour: Int, daysAhead: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        var out = [PauseChoice(title: String(localized: "For an hour"), date: now.addingTimeInterval(3600)),
                   PauseChoice(title: String(localized: "For two hours"), date: now.addingTimeInterval(7200))]
        let hour = calendar.component(.hour, from: now)
        if hour < 16 { out.append(PauseChoice(title: String(localized: "Until 4pm"), date: at(16, daysAhead: 0))) }
        out.append(PauseChoice(title: String(localized: "Until tomorrow morning"), date: at(8, daysAhead: 1)))
        out.append(PauseChoice(title: String(localized: "Until I turn it back on"), date: .distantFuture))
        return out
    }

    // MARK: Who alerts

    /// Whether mail from this address should set off an alert right now.
    func alerts(from address: String) -> Bool {
        guard vipOnly || paused else { return true }
        return isVIP(address)
    }

    /// Whether an inbox email is held out of sight by a pause: it came in after the pause began, from a non VIP.
    func holds(_ e: Email) -> Bool {
        guard paused, let since = pausedSince else { return false }
        return e.date >= since && !isVIP(e.sender.email)
    }

    /// Instant alerts read the same rules on the phone itself, from each account's alert record.
    private func share() {
        #if os(iOS)
        let list = Array(vips).sorted()
        for var r in PushRecords.all() {
            r.vips = list
            r.vipOnly = vipOnly
            r.pausedUntil = paused ? pausedUntil : nil
            PushRecords.save(r)
        }
        Task { @MainActor in await InstantAlerts.shared.tellRelayQuiet() }
        #endif
        Task { @MainActor in await Store.app.reloadList(quietly: true) }
    }
}

/// A line above the inbox while it's paused, with how much is waiting and a Resume button.
struct PausedBar: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var quiet = Quiet.shared

    var body: some View {
        if quiet.paused, store.showsInbox {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle.fill").foregroundStyle(Look.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(until).font(.footnote.weight(.semibold))
                    Text(store.held == 0 ? String(localized: "Nothing waiting yet. VIPs still come through.")
                         : store.held == 1 ? String(localized: "1 email waiting. VIPs still come through.")
                         : String(localized: "\(store.held) emails waiting. VIPs still come through."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { quiet.resume() } label: { Label("Resume", systemImage: "play.fill") }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Look.accent.opacity(0.08))
        }
    }

    private var until: String {
        guard let d = quiet.pausedUntil, d != .distantFuture else { return String(localized: "Inbox paused") }
        return String(localized: "Inbox paused until \(Snooze.when(d))")
    }
}

/// The Pause inbox menu, for the list's toolbar.
struct PauseMenu: View {
    @ObservedObject private var quiet = Quiet.shared

    var body: some View {
        Menu {
            if quiet.paused {
                Button { quiet.resume() } label: { Label("Resume inbox", systemImage: "play.fill") }
            } else {
                ForEach(Quiet.pauseChoices()) { c in
                    Button { quiet.pause(until: c.date) } label: { Label(c.title, systemImage: "pause") }
                }
            }
            Divider()
            Toggle(isOn: $quiet.vipOnly) { Label("Only VIPs alert me", systemImage: "star.circle") }
        } label: {
            Label(quiet.paused ? "Inbox paused" : "Pause inbox", systemImage: quiet.paused ? "pause.circle.fill" : "pause.circle")
        }
        .help("Pause inbox: hold new mail, VIPs still come through")
    }
}

/// Add or remove the sender as a VIP, for an email's menus.
struct VIPButton: View {
    let address: String
    @ObservedObject private var quiet = Quiet.shared

    var body: some View {
        if !address.isEmpty {
            let on = quiet.isVIP(address)
            Button { quiet.setVIP(address, !on) } label: {
                Label(on ? "Remove from VIPs" : "Add sender to VIPs", systemImage: on ? "star.slash" : "star.circle")
            }
        }
    }
}

/// Settings > Notifications: VIP only alerts and the VIP list.
struct VIPSettings: View {
    @ObservedObject private var quiet = Quiet.shared
    @State private var adding = ""

    var body: some View {
        Section {
            Toggle(isOn: $quiet.vipOnly) { Label("Only VIPs alert me", systemImage: "star.circle") }
            ForEach(Array(quiet.vips).sorted(), id: \.self) { a in
                HStack {
                    Label(a, systemImage: "star.fill").labelStyle(.titleAndIcon)
                    Spacer()
                    Button { quiet.setVIP(a, false) } label: { Label("Remove", systemImage: "minus.circle") }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            HStack {
                TextField("Add an email address", text: $adding)
                    #if os(iOS)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .onSubmit(add)
                Button(action: add) { Label("Add", systemImage: "plus.circle.fill") }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .disabled(!adding.contains("@"))
            }
        } header: { Text("VIPs") } footer: {
            Text("VIPs always come through, even with your inbox paused. With Only VIPs alert me on, everyone else's mail still arrives, just quietly. You can also add a sender from any email's menu. Kept on this device.")
        }
    }

    private func add() {
        guard adding.contains("@") else { return }
        quiet.setVIP(adding, true)
        adding = ""
    }
}
