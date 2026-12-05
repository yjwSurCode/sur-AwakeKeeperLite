import Foundation
import Observation

/// User settings persisted in `UserDefaults`.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    private enum Key {
        static let showDockIcon = "showDockIcon"
        static let sleepTimerMinutes = "sleepTimerMinutes"
        static let lidDidSetDisableSleep = "lidDidSetDisableSleep"
        static let lidPasswordlessInstalled = "lidPasswordlessInstalled"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showDockIcon: Bool {
        didSet { defaults.set(showDockIcon, forKey: Key.showDockIcon) }
    }

    /// Countdown length in minutes; `0` means no limit.
    var sleepTimerMinutes: Int {
        didSet { defaults.set(sleepTimerMinutes, forKey: Key.sleepTimerMinutes) }
    }

    /// This app turned on `SleepDisabled` and still needs to turn it off.
    var didSetDisableSleep: Bool {
        didSet { defaults.set(didSetDisableSleep, forKey: Key.lidDidSetDisableSleep) }
    }

    /// A sudoers rule for the closed-lid switch is installed.
    var passwordlessInstalled: Bool {
        didSet { defaults.set(passwordlessInstalled, forKey: Key.lidPasswordlessInstalled) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showDockIcon = defaults.bool(forKey: Key.showDockIcon)
        sleepTimerMinutes = max(0, defaults.integer(forKey: Key.sleepTimerMinutes))
        didSetDisableSleep = defaults.bool(forKey: Key.lidDidSetDisableSleep)
        passwordlessInstalled = defaults.bool(forKey: Key.lidPasswordlessInstalled)
    }
}
