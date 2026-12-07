import AppKit
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let log = AppInfo.logger("AppDelegate")

    private var powerStateObserver: PowerStateObserver?
    private var isRestoringSleepOnQuit = false
    private var terminationSignal: DispatchSourceSignal?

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
        _ = CPUTemperatureMonitor.shared
        // Keep Mac Awake starts on for this run. Keep Running with Lid Closed starts on until the user turns it off.
        SleepInhibitor.shared.set(.preventIdleSleep, enabled: true)
        Task { await LidCloseController.shared.enableOnLaunch() }
        restoreOnTerminationSignal()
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let lid = LidCloseController.shared
        guard lid.needsRestoreOnQuit || lid.isBusy else { return .terminateNow }
        // Wait until SleepDisabled is back off, so quitting does not leave the lid awake.
        guard !isRestoringSleepOnQuit else { return .terminateLater }
        isRestoringSleepOnQuit = true
        Task {
            let restored = await LidCloseController.shared.turnOffForQuit()
            self.isRestoringSleepOnQuit = false
            sender.reply(toApplicationShouldTerminate: restored)
        }
        return .terminateLater
    }

    /// `kill` and `killall` skip `applicationShouldTerminate`. Put the backlight and the closed-lid setting back first.
    /// A no-op handler rather than `SIG_IGN`: an ignored signal stays ignored in child processes such as `pmset`.
    private func restoreOnTerminationSignal() {
        signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                LidCloseController.shared.restoreBeforeExit()
            }
            exit(0)
        }
        source.resume()
        terminationSignal = source
    }

    func applicationWillTerminate(_ notification: Notification) {
        powerStateObserver?.stop()
        MemoryMonitor.shared.stop()
        CPUTemperatureMonitor.shared.stop()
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
