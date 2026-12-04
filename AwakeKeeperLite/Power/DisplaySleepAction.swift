import Foundation
import Observation
import os

/// Turns every display off immediately while keeping the system awake.
@MainActor
@Observable
final class DisplaySleepAction {
    static let shared = DisplaySleepAction(inhibitor: .shared)

    /// The message from the most recent failed attempt, cleared when a new attempt starts.
    private(set) var lastError: String?

    @ObservationIgnored private let inhibitor: SleepInhibitor
    @ObservationIgnored private let log = AppInfo.logger("DisplaySleepAction")

    init(inhibitor: SleepInhibitor) {
        self.inhibitor = inhibitor
    }

    func sleepDisplaysNow() {
        lastError = nil

        // A display assertion would wake the screens again straight away.
        if inhibitor.isActive(.keepDisplayAwake) {
            log.info("Turning off Keep Display On before sleeping the displays")
            inhibitor.set(.keepDisplayAwake, enabled: false)
        }
        // Background work should carry on while the screens are dark.
        if !inhibitor.isActive(.preventIdleSleep) {
            inhibitor.set(.preventIdleSleep, enabled: true)
        }

        Task { [weak self] in
            let failure = await Self.runPmset()
            guard let self else { return }
            if let failure {
                self.lastError = failure
                self.log.error("Sleeping the displays failed: \(failure, privacy: .public)")
            } else {
                self.log.info("Displays put to sleep")
            }
        }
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
