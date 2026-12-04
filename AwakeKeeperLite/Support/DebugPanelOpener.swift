#if DEBUG
import AppKit

/// Debug-only aids for UI snapshots, driven by environment variables:
/// - `AWAKEKEEPER_OPEN_PANEL`: open the menu bar panel shortly after launch.
/// - `AWAKEKEEPER_ACTIVATE`: turn Keep Mac Awake on at launch.
enum DebugPanelOpener {
    @MainActor
    static func openPanelIfRequested() {
        let environment = ProcessInfo.processInfo.environment

        if environment["AWAKEKEEPER_ACTIVATE"] != nil {
            SleepInhibitor.shared.set(.preventIdleSleep, enabled: true)
        }
        if environment["AWAKEKEEPER_RECLAIM"] != nil {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                MemoryReclaimer.shared.reclaim()
            }
        }
        guard environment["AWAKEKEEPER_OPEN_PANEL"] != nil else { return }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            StatusBarController.shared.openPanel()
        }
    }
}
#endif
