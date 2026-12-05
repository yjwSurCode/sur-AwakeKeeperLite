import AppKit
import Observation
import os

/// Turns every display off immediately while keeping the system awake.
/// Keep Display On has to be released for the screens to go dark; it comes back when they wake.
@MainActor
@Observable
final class DisplaySleepAction {
    static let shared = DisplaySleepAction(inhibitor: .shared)

    /// The message from the most recent failed attempt, cleared when a new attempt starts.
    private(set) var lastError: String?

    @ObservationIgnored private let inhibitor: SleepInhibitor
    @ObservationIgnored private let log = AppInfo.logger("DisplaySleepAction")
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    init(inhibitor: SleepInhibitor) {
        self.inhibitor = inhibitor
    }

    func sleepDisplaysNow() {
        lastError = nil

        // Background work should carry on while the screens are dark. Turned on first, so the inhibitor
        // never goes idle in between and the countdown keeps its deadline.
        if !inhibitor.isActive(.preventIdleSleep) {
            inhibitor.set(.preventIdleSleep, enabled: true, restartingCountdown: false)
        }
        // A display assertion would wake the screens again straight away.
        if inhibitor.isActive(.keepDisplayAwake) {
            log.info("Turning off Keep Display On until the displays wake")
            inhibitor.set(.keepDisplayAwake, enabled: false, restartingCountdown: false)
            restoreDisplayAssertionOnWake()
        }

        Task { [weak self] in
            let failure = await Self.runPmset()
            guard let self else { return }
            if let failure {
                self.lastError = failure
                self.log.error("Sleeping the displays failed: \(failure, privacy: .public)")
                if self.wakeObserver != nil {
                    self.displaysDidWake()
                }
            } else {
                self.log.info("Displays put to sleep")
            }
        }
    }

    /// Turns Keep Display On back on the first time the screens wake, unless the countdown ended or every mode was switched off meanwhile.
    private func restoreDisplayAssertionOnWake() {
        guard wakeObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DisplaySleepAction.shared.displaysDidWake()
            }
        }
    }

    private func displaysDidWake() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
        guard inhibitor.isActive else { return }
        log.info("Displays woke, turning Keep Display On back on")
        inhibitor.set(.keepDisplayAwake, enabled: true, restartingCountdown: false)
    }

    private enum PmsetError: LocalizedError {
        case launchFailed(String)
        case nonZeroExit(Int32)
        case timedOut(Int)

        var errorDescription: String? {
            switch self {
            case .launchFailed(let reason):
                String(localized: "Couldn't run pmset: \(reason)")
            case .nonZeroExit(let code):
                String(localized: "pmset exited with code \(code).")
            case .timedOut(let seconds):
                String(localized: "pmset didn't respond within \(seconds) seconds and was stopped.")
            }
        }
    }

    private nonisolated static let timeoutSeconds = 5
    private nonisolated static let pollInterval = Duration.milliseconds(20)

    /// Runs `pmset displaysleepnow` off the main actor. Returns a user-facing message on failure.
    @concurrent
    private nonisolated static func runPmset() async -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return PmsetError.launchFailed(error.localizedDescription).localizedDescription
        }

        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while process.isRunning {
            if ContinuousClock.now >= deadline {
                process.terminate()
                return PmsetError.timedOut(timeoutSeconds).localizedDescription
            }
            try? await Task.sleep(for: pollInterval)
        }

        guard process.terminationStatus == 0 else {
            return PmsetError.nonZeroExit(process.terminationStatus).localizedDescription
        }
        return nil
    }
}
