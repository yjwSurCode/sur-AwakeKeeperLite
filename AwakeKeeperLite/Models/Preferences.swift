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
    }

    @ObservationIgnored private let defaults: UserDefaults

    var showDockIcon: Bool {
        didSet { defaults.set(showDockIcon, forKey: Key.showDockIcon) }
    }

    /// Countdown length in minutes; `0` means no limit.
    var sleepTimerMinutes: Int {
        didSet { defaults.set(sleepTimerMinutes, forKey: Key.sleepTimerMinutes) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showDockIcon = defaults.bool(forKey: Key.showDockIcon)
        sleepTimerMinutes = max(0, defaults.integer(forKey: Key.sleepTimerMinutes))
    }
}
