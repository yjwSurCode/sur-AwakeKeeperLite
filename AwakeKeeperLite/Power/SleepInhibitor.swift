import Foundation
import Observation
import os

/// Tracks which sleep-blocking modes are on and turns them all off when the countdown ends.
@MainActor
@Observable
final class SleepInhibitor {
    static let shared = SleepInhibitor(preferences: .shared)

    private(set) var activeModes: Set<SleepBlockMode> = []
    /// When the countdown will turn every mode off; `nil` while idle or with no limit.
    private(set) var expiresAt: Date?

    @ObservationIgnored private let managers: [SleepBlockMode: PowerAssertionManager]
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let log = AppInfo.logger("SleepInhibitor")

    init(preferences: Preferences) {
        self.preferences = preferences
        var managers: [SleepBlockMode: PowerAssertionManager] = [:]
        for mode in SleepBlockMode.allCases {
            managers[mode] = PowerAssertionManager(
                type: mode.assertionType,
                reason: "\(AppInfo.displayName) - \(mode.rawValue)"
            )
        }
        self.managers = managers
    }

    var isActive: Bool { !activeModes.isEmpty }

    func isActive(_ mode: SleepBlockMode) -> Bool {
        activeModes.contains(mode)
    }

    /// Turns one mode on or off. A change the user makes restarts the countdown from now; the app's own
    /// changes, such as Sleep Displays Now swapping modes, pass `restartingCountdown: false` and keep the deadline.
    func set(_ mode: SleepBlockMode, enabled: Bool, restartingCountdown: Bool = true) {
        guard let manager = managers[mode] else { return }

        if enabled {
            if manager.activate() {
                activeModes.insert(mode)
            } else {
                log.error("Could not enable mode=\(mode.rawValue, privacy: .public)")
                activeModes.remove(mode)
            }
        } else {
            manager.release()
            activeModes.remove(mode)
        }
        if restartingCountdown || expiresAt == nil || !isActive {
            scheduleExpiry()
        }
    }

    func disableAll() {
        for manager in managers.values {
            manager.release()
        }
        activeModes.removeAll()
        scheduleExpiry()
        log.info("All assertions turned off")
    }

    /// Call after the countdown length changes so a running countdown picks up the new value.
    func timerDidChange() {
        scheduleExpiry()
    }

    /// Call after the system wakes: the countdown may have ended while asleep, and the
    /// system may have dropped assertions that are supposed to be held.
    func verifyAfterWake() {
        log.info("System woke up, verifying assertions")

        if let expiresAt, expiresAt <= Date() {
            log.info("Countdown ended, turning all assertions off")
            disableAll()
            return
        }
        for mode in activeModes {
            guard let manager = managers[mode], !manager.isActive else { continue }
            log.info("Assertion missing after wake, recreating mode=\(mode.rawValue, privacy: .public)")
            if !manager.activate() {
                activeModes.remove(mode)
            }
        }
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        expiryTask = nil

        let minutes = preferences.sleepTimerMinutes
        guard isActive, minutes >= 1 else {
            expiresAt = nil
            return
        }

        expiresAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        // The continuous clock keeps running while the Mac sleeps, so the deadline is wall-clock.
        let deadline = ContinuousClock.now + .seconds(minutes * 60)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.log.info("Countdown ended, turning all assertions off")
            self.disableAll()
        }
    }
}
