import Foundation
import Observation
import ServiceManagement
import os

/// Registers the app as a login item through `SMAppService`.
@MainActor
@Observable
final class LaunchAtLogin {
    static let shared = LaunchAtLogin()

    private(set) var isEnabled: Bool
    /// Registered, but the user still has to allow it under Login Items in System Settings.
    private(set) var needsApproval: Bool
    /// The message from the most recent failed change, cleared on the next attempt.
    private(set) var lastError: String?

    @ObservationIgnored private let log = AppInfo.logger("LaunchAtLogin")

    init() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
    }

    /// The switch can also be changed in System Settings, so the state is read again whenever the panel opens.
    func refresh() {
        let status = SMAppService.mainApp.status
        isEnabled = status == .enabled
        needsApproval = status == .requiresApproval
    }

    func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let reason = error.localizedDescription
            lastError = String(localized: "Couldn't change this setting: \(reason)")
            log.error("Changing open-at-login failed enabled=\(enabled) error=\(reason, privacy: .public)")
        }
        // Re-read the real state so the toggle never claims something the system rejected.
        refresh()
        if enabled, needsApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
