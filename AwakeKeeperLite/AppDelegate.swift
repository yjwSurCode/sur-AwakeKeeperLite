import AppKit
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let log = AppInfo.logger("AppDelegate")

    private var powerStateObserver: PowerStateObserver?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--unregister-login-item") {
            LaunchAtLogin.shared.setEnabled(false)
            let stillEnabled = LaunchAtLogin.shared.isEnabled
            fputs(stillEnabled ? "login-item still enabled\n" : "login-item disabled\n", stderr)
            exit(stillEnabled ? 1 : 0)
        }

        Self.log.info("\(AppInfo.displayName, privacy: .public) launched")
        Self.applyDockIconPolicy(showDockIcon: Preferences.shared.showDockIcon)
        _ = MemoryMonitor.shared
        FrontAppTracker.shared.start()
        // Keep Mac Awake starts on. The choice lasts for this session only.
        SleepInhibitor.shared.set(.preventIdleSleep, enabled: true)
        StatusBarController.shared.install()
        ScreenshotHotkey.shared.install()
        if CommandLine.arguments.contains("--register-login-item") {
            LaunchAtLogin.shared.setEnabled(true)
            Self.log.info("Login item register requested enabled=\(LaunchAtLogin.shared.isEnabled)")
        }
        powerStateObserver = PowerStateObserver {
            SleepInhibitor.shared.verifyAfterWake()
        }
        #if DEBUG
        DebugPanelOpener.openPanelIfRequested()
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        powerStateObserver?.stop()
        MemoryMonitor.shared.stop()
        StatusBarController.shared.closePanel()
        SleepInhibitor.shared.disableAll()
        Self.log.info("\(AppInfo.displayName, privacy: .public) quit, assertions released")
    }

    /// Shows or hides the Dock icon. The app is an agent (`LSUIElement`), so the Dock icon
    /// only exists while the activation policy is `.regular`.
    static func applyDockIconPolicy(showDockIcon: Bool) {
        let policy: NSApplication.ActivationPolicy = showDockIcon ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }

        // Changing the policy deactivates the app, which would dismiss the open panel.
        let panelWasOpen = NSApp.keyWindow != nil
        NSApp.setActivationPolicy(policy)
        if panelWasOpen {
            NSApp.activate()
        }
        log.info("Dock icon policy changed showDockIcon=\(showDockIcon)")
    }
}
