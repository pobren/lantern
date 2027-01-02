// Lock with Face ID (Paul, 31 Dec 2026, for 1.9). Off by default, in Settings, Reading.
//
// When it's on, JMAP Connect asks for Face ID (Touch ID on the Mac and older iPhones, Optic ID on Vision Pro) when
// you come back to it after the time you choose, and covers your mail while the app is in the app switcher. If the
// face or finger isn't recognised, the device passcode (or Mac password) works too, so nobody is ever locked out.
// Alerts, widgets and the Apple Watch are not affected: they show what you already allowed in their own settings.

import SwiftUI
import LocalAuthentication

enum AppLock {
    static let key = "appLock"
    static let afterKey = "appLockAfter"

    /// How long the app can be away before it asks again.
    struct After: Identifiable {
        let seconds: Int
        let label: LocalizedStringKey
        var id: Int { seconds }
    }
    static let choices: [After] = [
        After(seconds: 0, label: "Immediately"), After(seconds: 60, label: "After 1 minute"),
        After(seconds: 900, label: "After 15 minutes"), After(seconds: 3600, label: "After 1 hour"),
    ]

    enum Kind { case face, touch, optic, passcode }

    /// What this device unlocks with, for the Settings label and the lock screen icon.
    static var kind: Kind {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return .passcode }
        switch context.biometryType {
        case .faceID: return .face
        case .touchID: return .touch
        case .opticID: return .optic
        default: return .passcode
        }
    }

    /// Whether the device can lock at all (it has a passcode, or a password on the Mac).
    static var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    static var icon: String {
        switch kind {
        case .face: return "faceid"
        case .touch: return "touchid"
        case .optic: return "opticid"
        case .passcode: return "lock.fill"
        }
    }

    /// Asks for Face ID, Touch ID or the passcode. True when the person is who they should be.
    static func check(_ context: LAContext = LAContext()) async -> Bool {
        context.localizedCancelTitle = String(localized: "Cancel")
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                    localizedReason: String(localized: "Unlock your email"))
        } catch {
            return false
        }
    }
}

/// Whether the app is locked right now, shared by every window.
@MainActor
final class AppLockModel: ObservableObject {
    static let shared = AppLockModel()

    /// Starts locked when the lock is on, so mail never shows before Face ID.
    @Published private(set) var locked = UserDefaults.standard.bool(forKey: AppLock.key)
    /// Covers the mail while the app is in the app switcher or behind another app.
    @Published private(set) var covered = false
    private var awaySince: Date?
    private var asking = false
    /// The Face ID prompt showing now, so a second try can cancel a stuck one.
    private var context: LAContext?
    /// When the last unlock finished. The Face ID prompt itself makes the app inactive and active again, which used to
    /// count as "away" and lock straight after unlocking, so the prompt came round again and again (Paul, 2 Jan 2027).
    private var unlockedAt = Date.distantPast

    private var on: Bool { UserDefaults.standard.bool(forKey: AppLock.key) }
    private var after: Int { UserDefaults.standard.integer(forKey: AppLock.afterKey) }

    func phaseChanged(to phase: ScenePhase) {
        guard on else { locked = false; covered = false; awaySince = nil; return }
        // Phase changes caused by the prompt itself (or just after it) aren't the person leaving the app.
        if asking || Date().timeIntervalSince(unlockedAt) < 2 {
            if phase == .active { covered = false }
            if phase != .background { return }
        }
        switch phase {
        case .active:
            covered = false
            if let since = awaySince, Date().timeIntervalSince(since) >= Double(after) { locked = true }
            awaySince = nil
            if locked { Task { await unlock() } }
        case .inactive:
            #if os(iOS)
            covered = true
            #endif
            if awaySince == nil { awaySince = Date() }
        case .background:
            covered = true
            if awaySince == nil { awaySince = Date() }
        @unknown default: break
        }
    }

    func unlock() async {
        guard locked else { return }
        // Pressing Unlock while a prompt is stuck cancels it and asks afresh.
        if asking { context?.invalidate() }
        let mine = LAContext()
        context = mine
        asking = true
        let ok = await AppLock.check(mine)
        guard context === mine else { return }   // a newer try took over
        context = nil
        asking = false
        unlockedAt = Date()
        if ok { locked = false; covered = false }
    }

    /// Turning the lock off (or on) in Settings: no lock until the app is next away.
    func settingChanged() {
        locked = false
        covered = false
        awaySince = nil
    }
}

/// The cover over a window while the app is locked: the app's name, a lock and an Unlock button.
struct AppLockCover: ViewModifier {
    @ObservedObject private var model = AppLockModel.shared
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .overlay {
                if model.locked || model.covered {
                    LockedView(showsButton: model.locked)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.locked || model.covered)
            .onChange(of: phase) { _, now in model.phaseChanged(to: now) }
            .task { if model.locked { await model.unlock() } }
    }
}

private struct LockedView: View {
    let showsButton: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: AppLock.icon)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                Text("JMAP Connect is locked")
                    .font(.title3.weight(.semibold))
                if showsButton {
                    Button {
                        Task { await AppLockModel.shared.unlock() }
                    } label: {
                        Label("Unlock", systemImage: AppLock.icon)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            .padding(32)
        }
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Covers this window while JMAP Connect is locked (Settings, Reading, Lock with Face ID).
    func appLock() -> some View { modifier(AppLockCover()) }
}

/// Settings, Reading: Lock with Face ID and how soon it asks again.
struct AppLockSetting: View {
    @AppStorage(AppLock.key) private var on = false
    @AppStorage(AppLock.afterKey) private var after = 0
    @State private var turningOn = false

    private var title: LocalizedStringKey {
        switch AppLock.kind {
        case .face: return "Lock with Face ID"
        case .touch: return "Lock with Touch ID"
        case .optic: return "Lock with Optic ID"
        case .passcode: return "Lock with your passcode"
        }
    }

    var body: some View {
        if AppLock.available {
            Section {
                // While Face ID asks, the switch shows on (and goes back off if it fails). It used to stay off until the
                // answer came, so the switch froze half way under the prompt (Paul, 2 Jan 2027: "looks corrupt").
                Toggle(isOn: Binding(get: { on || turningOn }, set: { want in
                    // Turning it on asks once first, so you know it works before it locks you out of the app.
                    if want {
                        guard !turningOn else { return }
                        turningOn = true
                        Task {
                            if await AppLock.check() { on = true; AppLockModel.shared.settingChanged() }
                            turningOn = false
                        }
                    } else {
                        on = false
                        AppLockModel.shared.settingChanged()
                    }
                })) {
                    Label(title, systemImage: AppLock.icon)
                }
                if on {
                    Picker("Ask again", selection: $after) {
                        ForEach(AppLock.choices) { c in Text(c.label).tag(c.seconds) }
                    }
                }
            } footer: {
                Text("Asks for your face, fingerprint or passcode when you come back to JMAP Connect, and hides your mail in the app switcher. Alerts and widgets follow their own settings.")
            }
        }
    }
}
