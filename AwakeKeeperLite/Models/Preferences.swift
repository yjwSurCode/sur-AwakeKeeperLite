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
        static let lidKeepOnBattery = "lidKeepOnBattery"
        static let lidEnabled = "lidEnabled"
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

    /// Closed-lid mode stays on with the power adapter unplugged, down to 10% battery.
    var lidKeepOnBattery: Bool {
        didSet { defaults.set(lidKeepOnBattery, forKey: Key.lidKeepOnBattery) }
    }

    /// Closed-lid mode turns on at launch. A missing value means on.
    var lidEnabled: Bool {
        didSet { defaults.set(lidEnabled, forKey: Key.lidEnabled) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showDockIcon = defaults.bool(forKey: Key.showDockIcon)
        sleepTimerMinutes = max(0, defaults.integer(forKey: Key.sleepTimerMinutes))
        didSetDisableSleep = defaults.bool(forKey: Key.lidDidSetDisableSleep)
        passwordlessInstalled = defaults.bool(forKey: Key.lidPasswordlessInstalled)
        lidKeepOnBattery = defaults.bool(forKey: Key.lidKeepOnBattery)
        // `bool(forKey:)` is false when the key is missing, so a first launch would stay off.
        lidEnabled = defaults.object(forKey: Key.lidEnabled) == nil || defaults.bool(forKey: Key.lidEnabled)
    }
}
