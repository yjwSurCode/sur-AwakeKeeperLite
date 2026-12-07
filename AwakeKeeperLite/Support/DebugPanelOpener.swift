#if DEBUG
import AppKit

/// Debug-only aids for UI snapshots, driven by environment variables:
/// - `AWAKEKEEPER_OPEN_PANEL`: open the menu bar panel shortly after launch.
/// - `AWAKEKEEPER_ACTIVATE`: turn Keep Mac Awake on at launch.
/// - `AWAKEKEEPER_RECLAIM`: run Free Memory at launch.
/// - `AWAKEKEEPER_LID_ON`: turn Keep Running with Lid Closed on at launch.
///
/// Read elsewhere, so the destructive buttons can be tried without touching real apps or data:
/// - `AWAKEKEEPER_RECLAIM_ONLY`: Free Memory only closes apps whose bundle path starts with this prefix.
/// - `AWAKEKEEPER_CLEAN_HOME`: Free Disk Space measures and cleans this folder instead of the home folder, and skips Docker.
/// - `AWAKEKEEPER_EJECT_TEST_VOLUME`: Eject treats the disk image with this volume name as the only external drive.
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
        if environment["AWAKEKEEPER_LID_ON"] != nil {
            Task { @MainActor in
                _ = await LidCloseController.shared.setEnabled(true)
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
