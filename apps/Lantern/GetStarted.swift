// The Get started box (Paul, 15 Dec 2026, after liking Aster Mail's): a short checklist at the bottom of the
// folders that helps new people find the things that make the app worth keeping: alerts, the folders that alert
// them, the widget and the Apple Watch app. Each item ticks itself when it's done, a bar shows how far along you
// are, it folds down to one line, and "Hide for good" removes it. It also goes for good once everything is done.
// Everything is checked on this device; nothing is sent anywhere.

import SwiftUI
import UserNotifications
#if os(iOS)
import WidgetKit
import WatchConnectivity
#endif

@MainActor
final class GetStarted: ObservableObject {
    static let shared = GetStarted()
    static let hiddenKey = "getStarted.hidden"
    static let foldedKey = "getStarted.folded"
    /// Set when you look at the alert folders from the box: keeping the Inbox only is a fine choice too.
    static let foldersSeenKey = "getStarted.foldersSeen"
    /// Set when you make a Masked Email address (MaskedEmail.swift).
    static let maskedKey = "getStarted.maskedMade"

    enum Step: String, CaseIterable, Identifiable {
        case account, alerts, folders, closedAlerts, widget, watch, secondAccount, masked
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .account: return "Add your mail account"
            case .alerts:
                #if os(iOS)
                return "Turn on instant alerts"
                #else
                return "Turn on alerts"
                #endif
            case .folders: return "Choose which folders alert you"
            case .closedAlerts: return "Keep alerts when the app is closed"
            case .widget: return "Add the widget to your Home Screen"
            case .watch: return "Set up the Apple Watch app"
            case .secondAccount: return "Add another account"
            case .masked: return "Make a Masked Email address"
            }
        }
    }

    @Published private(set) var done: Set<Step> = [.account]
    @Published private(set) var watchPaired = false
    /// False until the first check is done, so the box doesn't flash up for people who have done it all.
    @Published private(set) var checked = false
    private var widgetAdded = false
    private var alertsAllowed = false

    /// The steps that count towards "2 of 5", in order.
    func main(_ store: Store) -> [Step] {
        #if os(iOS)
        var s: [Step] = [.account, .alerts, .folders, .widget]
        if watchPaired { s.append(.watch) }
        return s
        #else
        return [.account, .alerts, .folders, .closedAlerts]
        #endif
    }

    /// The optional steps under "More you can do".
    func extra(_ store: Store) -> [Step] {
        var s: [Step] = [.secondAccount]
        if fastmail(store) != nil { s.append(.masked) }
        return s
    }

    func fastmail(_ store: Store) -> AccountState? {
        store.accounts.first { $0.account.kind == "fastmail" && !store.isSample($0) }
    }

    /// Whether the box shows: a real account is added, it isn't hidden and something is left to do.
    func shows(_ store: Store) -> Bool {
        guard checked, !Demo.launchedForScreens, !UserDefaults.standard.bool(forKey: Self.hiddenKey) else { return false }
        guard store.accounts.contains(where: { !store.isSample($0) }) else { return false }
        return !main(store).allSatisfy(done.contains)
    }

    /// Checks each step again. Called when the box appears, when the app comes back and when a sheet closes.
    func refresh(_ store: Store) async {
        let d = UserDefaults.standard
        let real = store.accounts.filter { !store.isSample($0) }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        alertsAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        #if os(iOS)
        widgetAdded = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            WidgetCenter.shared.getCurrentConfigurations { result in
                c.resume(returning: !((try? result.get()) ?? []).isEmpty)
            }
        }
        if WCSession.isSupported() { watchPaired = WCSession.default.activationState == .activated && WCSession.default.isPaired }
        #endif

        var now: Set<Step> = [.account]
        #if os(iOS)
        if alertsAllowed && d.bool(forKey: InstantAlerts.enabledKey) { now.insert(.alerts) }
        if widgetAdded { now.insert(.widget) }
        if WatchLink.shared.watchReady { now.insert(.watch) }
        #else
        if alertsAllowed && (d.object(forKey: Notifier.enabledKey) as? Bool ?? true) { now.insert(.alerts) }
        if MacBackground.menuBar && MacBackground.opensAtLogin { now.insert(.closedAlerts) }
        #endif
        if d.bool(forKey: Self.foldersSeenKey) || real.contains(where: { AlertFolders.chosen($0.id) != nil }) { now.insert(.folders) }
        if real.count > 1 { now.insert(.secondAccount) }
        if d.bool(forKey: Self.maskedKey) { now.insert(.masked) }
        done = now
        checked = true

        // All done: it never comes back, even if something is switched off later.
        if !real.isEmpty && main(store).allSatisfy(now.contains) { d.set(true, forKey: Self.hiddenKey) }
    }

    func hide() {
        UserDefaults.standard.set(true, forKey: Self.hiddenKey)
        objectWillChange.send()
    }
}

#if os(macOS)
extension Notification.Name {
    /// Asks the Settings window to show one page (GetStarted on the Mac).
    static let lanternSettingsPane = Notification.Name("lanternSettingsPane")
}
#endif

/// How to do the things the app can't do for you: add the widget, install the Watch app.
private struct HowTo: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let icon: String
    let steps: [LocalizedStringKey]
}

struct GetStartedCard: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var model = GetStarted.shared
    @AppStorage(GetStarted.foldedKey) private var folded = false
    @AppStorage(GetStarted.hiddenKey) private var hidden = false
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    @State private var settings: SettingsStart?
    @State private var masking: AccountState?
    @State private var howTo: HowTo?
    @State private var hiding = false

    var body: some View {
        Group {
            if !hidden && model.shows(store) { card }
        }
        .task { await model.refresh(store) }
        .onChange(of: phase) { _, p in if p == .active { Task { await model.refresh(store) } } }
        .onChange(of: store.accounts.count) { _, _ in Task { await model.refresh(store) } }
        #if os(iOS)
        .sheet(item: $settings, onDismiss: again) { s in SettingsView(start: s).environmentObject(store) }
        #endif
        .sheet(item: $masking, onDismiss: again) { s in MaskedEmailView(state: s) }
        .sheet(item: $howTo, onDismiss: again) { h in HowToSheet(how: h) }
        .confirmationDialog("Hide the Get started list for good?", isPresented: $hiding, titleVisibility: .visible) {
            Button("Hide for good", role: .destructive) { model.hide(); hidden = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can still find everything in Settings.")
        }
    }

    private func again() { Task { await model.refresh(store) } }

    private var card: some View {
        let main = model.main(store)
        let count = main.filter(model.done.contains).count
        return VStack(alignment: .leading, spacing: 8) {
            Button { withAnimation(.snappy) { folded.toggle() } } label: {
                HStack {
                    Text("Get started").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(count) of \(main.count)").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: folded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(folded ? Text("Shows the list") : Text("Folds the list away"))
            ProgressView(value: Double(count), total: Double(max(main.count, 1)))
                .tint(Look.accent)
            if !folded {
                VStack(spacing: 0) {
                    ForEach(main) { row($0) }
                }
                let extra = model.extra(store)
                if !extra.isEmpty {
                    HStack {
                        Text("More you can do")
                        Spacer()
                        Text("Optional")
                            .padding(.horizontal, 7).padding(.vertical, 1)
                            .overlay(Capsule().stroke(.quaternary))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 4)
                    VStack(spacing: 0) {
                        ForEach(extra) { row($0) }
                    }
                }
                Divider()
                Button { hiding = true } label: {
                    Label("Hide for good", systemImage: "eye.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Look.paper))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.quaternary))
    }

    private func row(_ step: GetStarted.Step) -> some View {
        let isDone = model.done.contains(step)
        return Button { open(step) } label: {
            HStack(spacing: 9) {
                Image(systemName: isDone ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isDone ? Look.accent : .secondary)
                    .font(.body)
                Text(step.title)
                    .font(.callout)
                    .strikethrough(isDone)
                    .foregroundStyle(isDone ? .secondary : .primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !isDone {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDone && step == .account)
        .accessibilityValue(isDone ? Text("Done") : Text("Not done"))
    }

    private func open(_ step: GetStarted.Step) {
        switch step {
        case .account:
            break
        case .alerts, .closedAlerts:
            showSettings(.notifications)
        case .folders:
            UserDefaults.standard.set(true, forKey: GetStarted.foldersSeenKey)
            showSettings(.notifications)
        case .secondAccount:
            showSettings(.accounts)
        case .masked:
            masking = model.fastmail(store)
        case .widget:
            howTo = HowTo(id: "widget", title: "Add the widget", icon: "square.grid.2x2", steps: [
                "Touch and hold an empty part of your Home Screen until the apps jiggle.",
                "Tap Edit at the top, then Add Widget.",
                "Search for JMAP Connect, pick a size and tap Add Widget.",
            ])
        case .watch:
            howTo = HowTo(id: "watch", title: "Set up the Apple Watch app", icon: "applewatch", steps: [
                "Open the Watch app on your iPhone.",
                "Scroll down to Available Apps.",
                "Tap Install next to JMAP Connect. Your accounts follow on their own.",
            ])
        }
    }

    private func showSettings(_ start: SettingsStart) {
        #if os(iOS)
        settings = start
        #else
        openSettings()
        NotificationCenter.default.post(name: .lanternSettingsPane, object: start)
        Task {
            if start == .notifications { await Notifier.ask() }
            try? await Task.sleep(nanoseconds: 300_000_000)
            NotificationCenter.default.post(name: .lanternSettingsPane, object: start)
        }
        #endif
    }
}

/// Where Settings opens from the Get started box.
enum SettingsStart: String, Identifiable {
    case notifications, accounts
    /// Only for the website shots (Demo.pane).
    case appearance, reading
    var id: String { rawValue }
}

private struct HowToSheet: View {
    let how: HowTo
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: how.icon)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Look.accent)
                    .frame(width: 60, height: 60)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Look.accent.opacity(0.12)))
                Text(how.title).font(.title2.weight(.semibold))
                ForEach(Array(how.steps.enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(i + 1)").font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: 24, height: 24).background(Circle().fill(Look.accent))
                        Text(s).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("This list ticks it off on its own once it's done.").font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Label("Done", systemImage: "checkmark") }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
