import Foundation
import Observation

/// Keeps the Mac from sleeping when the lid is closed by setting `SleepDisabled`
/// (`pmset -a disablesleep`). Closing the lid is a separate path from the idle-sleep
/// assertions, so this is not one of the `SleepBlockMode` switches.
///
/// The change needs root. The first switch asks for an administrator password.
/// "No Password Next Time" installs a sudoers rule that allows only the two
/// `pmset disablesleep` commands. Quitting, or turning the switch off, puts the
/// setting back. If the app exits while the setting is still on, the next launch
/// turns it off.
@MainActor
@Observable
final class LidCloseController {
    static let shared = LidCloseController()

    private(set) var isEnabled = false
    private(set) var isBusy = false
    private(set) var passwordlessEnabled = false
    private(set) var lastError: String?

    /// True when this app still owes the system a return to normal sleep.
    var needsRestoreOnQuit: Bool {
        isEnabled || preferences.didSetDisableSleep
    }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let log = AppInfo.logger("LidClose")
    @ObservationIgnored private var tail: Task<Void, Never>?

    init(preferences: Preferences) {
        self.preferences = preferences
        passwordlessEnabled = preferences.passwordlessInstalled
    }

    private convenience init() {
        self.init(preferences: .shared)
    }

    func setEnabled(_ enabled: Bool) async -> Bool {
        await perform {
            self.isBusy = true
            defer { self.isBusy = false }
            self.lastError = nil
            switch await LidCloseCommands.apply(enabled: enabled, passwordless: self.preferences.passwordlessInstalled) {
            case .applied:
                self.isEnabled = enabled
                self.preferences.didSetDisableSleep = enabled
                self.log.info("Closed-lid sleep setting applied enabled=\(enabled, privacy: .public)")
                return true
            case .canceled, .failed:
                self.lastError = enabled
                    ? String(localized: "Could not turn on closed-lid mode. Approval was canceled, or macOS did not accept it.")
                    : String(localized: "Could not turn off closed-lid mode. Approval was canceled, or macOS did not accept it.")
                self.log.error("Closed-lid sleep setting was not applied enabled=\(enabled, privacy: .public)")
                return false
            }
        }
    }

    /// Turns the setting off during quit. Waits out a change already in progress,
    /// then restores sleep only if that change left it disabled.
    func turnOffForQuit() async -> Bool {
        await perform {}
        guard needsRestoreOnQuit else { return true }
        return await setEnabled(false)
    }

    func setPasswordless(_ enabled: Bool) async {
        await perform {
            self.isBusy = true
            defer { self.isBusy = false }
            self.lastError = nil
            if enabled {
                let user = NSUserName()
                guard LidCloseCommands.isSafeSudoersUser(user) else {
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                guard await LidCloseCommands.installSudoers(user: user) else {
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                // Prove the rule with the value already in effect, so the check does not change it.
                guard let current = await LidCloseCommands.currentSleepDisabled(),
                      await LidCloseCommands.apply(enabled: current, passwordless: true, allowAdminPrompt: false) == .applied
                else {
                    _ = await LidCloseCommands.removeSudoers()
                    self.lastError = String(localized: "Could not allow switching without a password.")
                    return
                }
                self.preferences.passwordlessInstalled = true
                self.passwordlessEnabled = true
                self.log.info("Password-free closed-lid switch installed")
            } else {
                guard await LidCloseCommands.removeSudoers() else {
                    self.lastError = String(localized: "Could not remove password-free switching.")
                    return
                }
                self.preferences.passwordlessInstalled = false
                self.passwordlessEnabled = false
                self.log.info("Password-free closed-lid switch removed")
            }
        }
    }

    /// If a previous run left `SleepDisabled` on, turn it off. A manual `pmset`
    /// change made outside this app is left alone.
    func reconcileOnLaunch() async {
        await perform {
            if self.preferences.passwordlessInstalled, !LidCloseCommands.sudoersFileExists {
                self.preferences.passwordlessInstalled = false
                self.passwordlessEnabled = false
            }
            guard self.preferences.didSetDisableSleep else { return }
            self.log.info("Previous launch left closed-lid mode on; restoring sleep")
            switch await LidCloseCommands.apply(enabled: false, passwordless: self.preferences.passwordlessInstalled) {
            case .applied:
                self.preferences.didSetDisableSleep = false
                self.isEnabled = false
            case .canceled, .failed:
                self.isEnabled = true
                self.lastError = String(localized: "Could not turn off closed-lid mode. Approval was canceled, or macOS did not accept it.")
            }
        }
    }

    func dismissError() {
        lastError = nil
    }

    private func perform<T: Sendable>(_ body: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return await body()
        }
        tail = Task { _ = await task.value }
        return await task.value
    }
}

private enum LidCloseCommands {
    static let sudoersPath = "/etc/sudoers.d/awakekeeperlite"

    enum ApplyResult: Equatable {
        case applied
        case canceled
        case failed
    }

    static var sudoersFileExists: Bool {
        FileManager.default.fileExists(atPath: sudoersPath)
    }

    static func isSafeSudoersUser(_ user: String) -> Bool {
        !user.isEmpty && user.unicodeScalars.allSatisfy { scalar in
            CharacterSet.sudoersUser.contains(scalar)
        }
    }

    static func sudoersLine(user: String) -> String {
        "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    }

    /// `SleepDisabled` in `pmset -g` output. A missing key means the setting is off.
    static func sleepDisabledValue(in output: String) -> Bool {
        for raw in output.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: \.isWhitespace)
            guard let key = parts.first, key.caseInsensitiveCompare("SleepDisabled") == .orderedSame else { continue }
            return parts.count >= 2 && parts[1] == "1"
        }
        return false
    }

    /// `nil` when `pmset -g` cannot be read.
    static func currentSleepDisabled() async -> Bool? {
        guard let output = await pmsetSettings() else { return nil }
        return sleepDisabledValue(in: output)
    }

    static func apply(enabled: Bool, passwordless: Bool, allowAdminPrompt: Bool = true) async -> ApplyResult {
        let value = enabled ? "1" : "0"
        if passwordless {
            let sudo = await run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", value])
            if sudo.status == 0 {
                return await currentMatches(enabled) ? .applied : .failed
            }
            if !allowAdminPrompt { return .failed }
        } else if !allowAdminPrompt {
            return .failed
        }
        let admin = await runAdmin("/usr/bin/pmset -a disablesleep \(value)")
        if admin.canceled { return .canceled }
        return await currentMatches(enabled) ? .applied : .failed
    }

    static func installSudoers(user: String) async -> Bool {
        let path = "/tmp/awakekeeperlite-\(UUID().uuidString).sudoers"
        let body = """
        # Installed by AwakeKeeper Lite. Allows only the closed-lid sleep switch.
        \(sudoersLine(user: user))

        """
        do {
            try Data(body.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            return false
        }
        defer { try? FileManager.default.removeItem(atPath: path) }

        let command = """
        /usr/sbin/visudo -cf \(path) && \
        /usr/sbin/chown root:wheel \(path) && \
        /bin/chmod 0440 \(path) && \
        /bin/mv -f \(path) \(sudoersPath) && \
        { /usr/sbin/visudo -c || { /bin/rm -f \(sudoersPath); exit 1; }; }
        """
        let result = await runAdmin(command)
        return result.status == 0 && !result.canceled && sudoersFileExists
    }

    static func removeSudoers() async -> Bool {
        let result = await runAdmin("/bin/rm -f \(sudoersPath)")
        return result.status == 0 && !result.canceled && !sudoersFileExists
    }

    private static func currentMatches(_ enabled: Bool) async -> Bool {
        guard let output = await pmsetSettings() else { return false }
        return sleepDisabledValue(in: output) == enabled
    }

    private static func pmsetSettings() async -> String? {
        let result = await run("/usr/bin/pmset", ["-g"])
        guard result.status == 0 else { return nil }
        return String(data: result.stdout, encoding: .utf8)
    }

    private static func run(_ executable: String, _ arguments: [String]) async -> CommandResult {
        await Task.detached {
            runCommand(executable, arguments: arguments, timeout: 20)
        }.value
    }

    private static func runAdmin(_ command: String) async -> CommandResult {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        return await Task.detached {
            runCommand("/usr/bin/osascript", arguments: ["-e", script], timeout: 600)
        }.value
    }
}

private extension CommandResult {
    var canceled: Bool {
        let text = (String(data: stderr, encoding: .utf8) ?? "") + (String(data: stdout, encoding: .utf8) ?? "")
        return text.contains("-128")
            || text.localizedCaseInsensitiveContains("canceled")
            || text.contains("取消")
    }
}

private extension CharacterSet {
    static let sudoersUser = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
}
