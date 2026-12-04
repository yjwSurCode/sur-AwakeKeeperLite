import AppKit
import os

/// Reports system wake-ups so held assertions can be re-validated.
@MainActor
final class PowerStateObserver {
    private var wakeObserver: NSObjectProtocol?
    private let log = AppInfo.logger("PowerStateObserver")

    init(onWake: @escaping @MainActor () -> Void) {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { onWake() }
        }
        log.info("Started observing system wake notifications")
    }

    func stop() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = nil
    }
}
